// SPDX-License-Identifier: MPL-2.0
package app.kinolune.servers

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import app.kinolune.R
import java.io.File
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * «Найден новый сервер Kinolune» on Android with the app closed (SRV-023, ADR-0192): a periodic WorkManager check
 * (Android's minimum is 15 minutes; Doze may delay it) on Wi-Fi with the battery not low. It browses
 * `_projectalpha._tcp` with the system's NSD for [BROWSE_MS], and posts a notification for each server with TXT
 * `setup=1` that was not shown yet; a tap opens `kinolune://setup?server=<id>` in the app, which checks the LAN
 * again before it opens the setup. No internet, no Dart: the system's mDNS needs no multicast lock either.
 */
class ServerNoticeWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        val dir = inputData.getString(KEY_DATA_DIR)?.let(::File) ?: return Result.success()
        val prefs = read(File(dir, ServerNoticePlan.PREFS_FILE))
        if (!ServerNoticePlan.enabled(prefs)) return Result.success()
        val found = try {
            browse(applicationContext)
        } catch (e: Exception) {
            Log.w(TAG, "NSD failed: $e")
            return Result.success()
        }
        val seenFile = File(dir, ServerNoticePlan.SEEN_FILE)
        val seen = ServerNoticePlan.parseSeen(read(seenFile))
        val now = System.currentTimeMillis() / 1000
        val shown = ServerNoticePlan.toNotify(found, seen, now).filter { notify(applicationContext, it, prefs) }
        if (shown.isNotEmpty()) {
            try {
                val tmp = File(dir, ServerNoticePlan.SEEN_FILE + ".tmp")
                tmp.writeText(ServerNoticePlan.withSeen(seen, shown.map { it.id }, now))
                tmp.renameTo(seenFile)
            } catch (e: Exception) {
                Log.w(TAG, "cannot save shown servers: $e")
            }
        }
        return Result.success()
    }

    @Suppress("DEPRECATION")
    private fun browse(context: Context): List<ServerNoticePlan.Found> {
        val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
        val queue = LinkedBlockingQueue<NsdServiceInfo>()
        val found = ConcurrentHashMap<String, ServerNoticePlan.Found>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onServiceFound(info: NsdServiceInfo) {
                queue.add(info)
            }

            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, code: Int) {
                Log.w(TAG, "discovery failed: $code")
            }

            override fun onStopDiscoveryFailed(type: String, code: Int) {}
        }
        nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        val deadline = System.currentTimeMillis() + BROWSE_MS
        try {
            while (!isStopped) {
                val left = deadline - System.currentTimeMillis()
                if (left <= 0) break
                val info = queue.poll(left, TimeUnit.MILLISECONDS) ?: break
                // One resolve at a time: older Android refuses parallel ones.
                val done = CountDownLatch(1)
                nsd.resolveService(info, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, code: Int) {
                        done.countDown()
                    }

                    override fun onServiceResolved(info: NsdServiceInfo) {
                        val txt = info.attributes
                        fun value(key: String) = txt[key]?.let { String(it, Charsets.UTF_8) }
                        val id = value("id")
                        if (id != null) {
                            found[id] = ServerNoticePlan.Found(
                                id = id,
                                name = value("name")?.takeIf { it.isNotBlank() } ?: info.serviceName,
                                needsSetup = value("setup") == "1",
                            )
                        }
                        done.countDown()
                    }
                })
                done.await(RESOLVE_MS, TimeUnit.MILLISECONDS)
            }
        } finally {
            try {
                nsd.stopServiceDiscovery(listener)
            } catch (e: IllegalArgumentException) {
                // Discovery never started.
            }
        }
        return found.values.toList()
    }

    companion object {
        private const val TAG = "ServerNotices"
        private const val SERVICE_TYPE = "_projectalpha._tcp"
        private const val CHANNEL_ID = "server_notices"
        private const val WORK_NAME = "app.kinolune.servers.lan_check"
        private const val KEY_DATA_DIR = "dataDir"
        private const val BROWSE_MS = 20_000L
        private const val RESOLVE_MS = 5_000L

        /** Turns the periodic check on or off (`app.kinolune/device` `serverNotices`). */
        fun schedule(context: Context, on: Boolean, dataDir: String?) {
            val wm = WorkManager.getInstance(context.applicationContext)
            if (!on || dataDir == null) {
                wm.cancelUniqueWork(WORK_NAME)
                return
            }
            val request = PeriodicWorkRequestBuilder<ServerNoticeWorker>(15, TimeUnit.MINUTES)
                .setConstraints(
                    Constraints.Builder()
                        // Wi-Fi (or Ethernet): the home network, not mobile data.
                        .setRequiredNetworkType(NetworkType.UNMETERED)
                        .setRequiresBatteryNotLow(true)
                        .build(),
                )
                .setInputData(workDataOf(KEY_DATA_DIR to dataDir))
                .build()
            wm.enqueueUniquePeriodicWork(WORK_NAME, ExistingPeriodicWorkPolicy.UPDATE, request)
        }

        private fun read(file: File): String? = try {
            if (file.exists()) file.readText() else null
        } catch (e: Exception) {
            null
        }

        /** Posts the notification; false when notifications are off for the app. */
        private fun notify(context: Context, server: ServerNoticePlan.Found, prefs: String?): Boolean {
            if (Build.VERSION.SDK_INT >= 33 &&
                context.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
            val res = localized(context, ServerNoticePlan.locale(prefs))
            val nm = context.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_ID,
                        res.getString(R.string.server_notice_channel),
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ),
                )
            }
            val open = Intent(Intent.ACTION_VIEW, Uri.parse(ServerNoticePlan.setupLink(server.id)))
                .setPackage(context.packageName)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val id = ServerNoticePlan.notificationId(server.id)
            val notification = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle(res.getString(R.string.server_notice_title))
                .setContentText(res.getString(R.string.server_notice_body, server.name))
                .setCategory(NotificationCompat.CATEGORY_RECOMMENDATION)
                .setAutoCancel(true)
                .setContentIntent(
                    PendingIntent.getActivity(
                        context,
                        id,
                        open,
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                    ),
                )
                .build()
            return try {
                NotificationManagerCompat.from(context).notify(id, notification)
                true
            } catch (e: SecurityException) {
                false
            }
        }

        private fun localized(context: Context, language: String?): Context {
            if (language == null) return context
            val config = Configuration(context.resources.configuration)
            config.setLocale(Locale.forLanguageTag(language))
            return context.createConfigurationContext(config)
        }
    }
}
