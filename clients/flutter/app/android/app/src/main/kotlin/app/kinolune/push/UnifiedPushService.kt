// SPDX-License-Identifier: MPL-2.0
package app.kinolune.push

import org.unifiedpush.android.connector.FailedReason
import org.unifiedpush.android.connector.PushService
import org.unifiedpush.android.connector.data.PushEndpoint
import org.unifiedpush.android.connector.data.PushMessage

/**
 * SUB-013: pushes through UnifiedPush (no Google; a distributor app such as ntfy). The endpoint goes to our backend
 * as this device's push address; a message body is the sealed notice.
 */
class UnifiedPushService : PushService() {
    override fun onNewEndpoint(endpoint: PushEndpoint, instance: String) {
        PushStore.setAddress(this, "unifiedpush", endpoint.url)
    }

    override fun onMessage(message: PushMessage, instance: String) {
        PushNotify.received(this, String(message.content, Charsets.UTF_8).trim())
    }

    override fun onRegistrationFailed(reason: FailedReason, instance: String) {
        PushStore.setAddress(this, "unifiedpush", null)
    }

    override fun onUnregistered(instance: String) {
        PushStore.setAddress(this, "unifiedpush", null)
    }
}
