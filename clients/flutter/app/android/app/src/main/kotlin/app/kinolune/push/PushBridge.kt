// SPDX-License-Identifier: MPL-2.0
package app.kinolune.push

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.unifiedpush.android.connector.UnifiedPush

/**
 * SUB-013: the channel `app.kinolune/push`.
 * - `register(fcm)`: starts the push channels: UnifiedPush when a distributor is installed, FCM in builds with
 *   Google services when `fcm` (Firebase options) is given. Addresses come back through `address` calls to Dart.
 * - `addresses`: the addresses known now (`{platform: token}`).
 * - `takePending`: the sealed pushes received since the last call.
 * Dart gets `address` (`{platform, token}`) and `pending` (nothing: call `takePending`) calls.
 */
class PushBridge private constructor(private val context: Context, private val channel: MethodChannel) {
    private val main = Handler(Looper.getMainLooper())

    fun deliver() {
        main.post { channel.invokeMethod("pending", null) }
    }

    companion object {
        @Volatile var live: PushBridge? = null

        fun attach(context: Context, engine: FlutterEngine) {
            val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "app.kinolune/push")
            val bridge = PushBridge(context, ch)
            live = bridge
            PushStore.onAddress = { platform, token ->
                bridge.main.post { ch.invokeMethod("address", mapOf("platform" to platform, "token" to token)) }
            }
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "register" -> {
                        @Suppress("UNCHECKED_CAST")
                        val fcm = call.argument<Map<String, String>>("fcm")
                        if (fcm != null) FcmBridge.register(context, fcm)
                        if (UnifiedPush.getDistributors(context).isNotEmpty()) {
                            UnifiedPush.tryUseDefaultDistributor(context) { ok ->
                                if (ok) UnifiedPush.register(context, "default", "Kinolune", null)
                            }
                        }
                        result.success(FcmBridge.available)
                    }
                    "addresses" -> result.success(PushStore.addresses(context))
                    "takePending" -> result.success(PushStore.takePending(context))
                    else -> result.notImplemented()
                }
            }
        }

        fun detach() {
            live = null
            PushStore.onAddress = null
        }
    }
}
