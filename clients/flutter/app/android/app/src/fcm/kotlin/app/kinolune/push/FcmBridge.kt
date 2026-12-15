// SPDX-License-Identifier: MPL-2.0
package app.kinolune.push

import android.content.Context
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging

/**
 * SUB-013: FCM (Android with Google services). Firebase is set up from the options the app passes (its
 * `KINOLUNE_FCM_*` build settings) instead of a google-services.json, and the options are kept so a process started
 * by a push (no Dart) can set it up too.
 */
object FcmBridge {
    const val available = true

    fun ensure(context: Context): Boolean {
        if (FirebaseApp.getApps(context).isNotEmpty()) return true
        val o = PushStore.fcmOptions(context) ?: return false
        val app = o["appId"].orEmpty()
        val key = o["apiKey"].orEmpty()
        val project = o["projectId"].orEmpty()
        val sender = o["senderId"].orEmpty()
        if (app.isEmpty() || key.isEmpty() || project.isEmpty() || sender.isEmpty()) return false
        FirebaseApp.initializeApp(
            context,
            FirebaseOptions.Builder()
                .setApplicationId(app)
                .setApiKey(key)
                .setProjectId(project)
                .setGcmSenderId(sender)
                .build(),
        )
        return true
    }

    fun register(context: Context, options: Map<String, String>) {
        PushStore.putFcmOptions(context, options)
        if (!ensure(context)) return
        FirebaseMessaging.getInstance().token.addOnSuccessListener { token ->
            if (!token.isNullOrEmpty()) PushStore.setAddress(context, "fcm", token)
        }
    }
}
