// SPDX-License-Identifier: MPL-2.0
package app.kinolune.push

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import app.kinolune.MainActivity
import app.kinolune.R

/**
 * SUB-013: a push that arrives while the app is closed. Its content is sealed with the family key and only the app
 * opens it, so the system shows a neutral line («Новое уведомление»); a tap opens the app, which shows the real one.
 */
object PushNotify {
    private const val CHANNEL_ID = "kinolune_push"
    private const val ID = 0x5013

    fun neutral(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, context.getString(R.string.push_channel), NotificationManager.IMPORTANCE_DEFAULT),
            )
        }
        val open = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val n = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_kinolune)
            .setContentTitle(context.getString(R.string.push_title))
            .setContentText(context.getString(R.string.push_body))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            NotificationManagerCompat.from(context).notify(ID, n)
        } catch (_: SecurityException) {
            // No notification permission: the app shows it when opened.
        }
    }

    /** A push arrived: kept for the app, shown neutrally unless the app is in front (it shows the real one). */
    fun received(context: Context, sealed: String) {
        if (!sealed.startsWith("sb1.") || sealed.length > 4096) return
        PushStore.addPending(context, sealed)
        val bridge = PushBridge.live
        if (bridge != null) bridge.deliver() else neutral(context)
    }
}
