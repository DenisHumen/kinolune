// SPDX-License-Identifier: MPL-2.0
package app.kinolune.push

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

/** SUB-013: FCM data messages (`{k}`: the sealed notice) and token changes. */
class KinoluneFcmService : FirebaseMessagingService() {
    override fun onCreate() {
        // A process started by a push: Firebase from the kept options.
        FcmBridge.ensure(this)
        super.onCreate()
    }

    override fun onNewToken(token: String) {
        PushStore.setAddress(this, "fcm", token)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val sealed = message.data["k"] ?: return
        PushNotify.received(this, sealed)
    }
}
