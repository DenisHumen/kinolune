// SPDX-License-Identifier: MPL-2.0
package app.kinolune

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * «Поделиться → Kinolune» (UI-035, LIB-027): files another app shares (`ACTION_SEND`,
 * `ACTION_SEND_MULTIPLE`) are copied into `cache/shared/<time>/` under their own names and handed to Dart,
 * which uploads them to the library or to «Личное».
 *
 * Channel `app.kinolune/share`:
 * * `take()` — the paths of a share that arrived before Dart was listening (a cold start), or an empty list;
 * * `takeFailed()` — how many files of such a share could not be read or copied;
 * * `shareText(text)` — the system share menu with a link (TWI-040 «Поделиться» of a clip); `true` if shown;
 * * `shared(paths)` — Dart is told of a share that arrives while it runs. Dart answers `true` once it took them;
 *   otherwise they wait for `take`;
 * * `failed(count)` — files that could not be read or copied (a full device); same answer, then `takeFailed`.
 *
 * Copies run on a background thread: a video from the gallery can take a while.
 */
object ShareBridge {
    private const val TAG = "KinoluneShare"
    private const val CHANNEL = "app.kinolune/share"

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor { r -> Thread(r, "kinolune-share").apply { isDaemon = true } }
    private lateinit var app: Context
    private var channel: MethodChannel? = null
    private val pending = mutableListOf<String>()
    private var pendingFailed = 0

    fun attach(context: Context, engine: FlutterEngine) {
        app = context.applicationContext
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "take" -> {
                    result.success(ArrayList(pending))
                    pending.clear()
                }
                "takeFailed" -> {
                    result.success(pendingFailed)
                    pendingFailed = 0
                }
                "shareText" -> result.success(shareText(call.arguments as? String))
                else -> result.notImplemented()
            }
        }
    }

    private fun shareText(text: String?): Boolean {
        if (text.isNullOrEmpty()) return false
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        val chooser = Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            app.startActivity(chooser)
            true
        } catch (e: Exception) {
            Log.w(TAG, "No app to share with", e)
            false
        }
    }

    /** The shared files of [intent], if it is a share; `true` if it was one. */
    fun onIntent(intent: Intent?): Boolean {
        val uris = urisOf(intent)
        if (uris.isEmpty()) return false
        val resolver = app.contentResolver
        io.execute {
            val dir = File(app.cacheDir, "shared/${System.currentTimeMillis()}").apply { mkdirs() }
            val paths = uris.mapNotNull { copy(resolver, it, dir) }
            Log.i(TAG, "${paths.size} of ${uris.size} shared files copied")
            main.post {
                if (paths.isNotEmpty()) deliver(paths)
                if (paths.size < uris.size) deliverFailed(uris.size - paths.size)
            }
        }
        return true
    }

    private fun deliver(paths: List<String>) {
        pending.addAll(paths)
        val ch = channel ?: return
        ch.invokeMethod(
            "shared",
            ArrayList(paths),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (result == true) pending.removeAll(paths.toSet())
                }

                override fun error(code: String, message: String?, details: Any?) {}
                override fun notImplemented() {}
            },
        )
    }

    private fun deliverFailed(count: Int) {
        pendingFailed += count
        channel?.invokeMethod(
            "failed",
            count,
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (result == true) pendingFailed = maxOf(0, pendingFailed - count)
                }

                override fun error(code: String, message: String?, details: Any?) {}
                override fun notImplemented() {}
            },
        )
    }

    @Suppress("DEPRECATION")
    private fun urisOf(intent: Intent?): List<Uri> = when (intent?.action) {
        Intent.ACTION_SEND -> listOfNotNull(
            if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            },
        )
        Intent.ACTION_SEND_MULTIPLE -> (
            if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            ).orEmpty()
        else -> emptyList()
    }

    private fun copy(resolver: ContentResolver, uri: Uri, dir: File): String? {
        var out: File? = null
        return try {
            val name = ShareNames.safe(displayName(resolver, uri) ?: uri.lastPathSegment)
            val to = ShareNames.free(dir, name).also { out = it }
            resolver.openInputStream(uri)?.use { input -> to.outputStream().use { input.copyTo(it, 1 shl 16) } }
                ?: return null
            to.absolutePath
        } catch (e: Exception) {
            Log.w(TAG, "cannot read a shared file: ${e.javaClass.simpleName}")
            // Half a film would only keep a full device full.
            out?.delete()
            null
        }
    }

    private fun displayName(resolver: ContentResolver, uri: Uri): String? =
        if (uri.scheme == ContentResolver.SCHEME_CONTENT) {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            }
        } else {
            uri.lastPathSegment
        }
}

/** File names of shared files (pure, unit-tested). */
object ShareNames {
    /** One path component without separators or control characters; `file` if nothing is left. */
    fun safe(name: String?): String {
        val clean = name.orEmpty().substringAfterLast('/').substringAfterLast('\\')
            .filter { it >= ' ' && it != ':' }
            .trim()
        return if (clean.isEmpty() || clean == "." || clean == "..") "file" else clean
    }

    /** [name] in [dir], or `name (2).ext`… if it is taken. */
    fun free(dir: File, name: String): File {
        var f = File(dir, name)
        var n = 2
        val dot = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
        while (f.exists()) {
            f = File(dir, "${name.substring(0, dot)} ($n)${name.substring(dot)}")
            n++
        }
        return f
    }
}
