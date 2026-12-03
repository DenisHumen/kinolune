// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player.flutter

import android.app.Activity
import android.content.Intent
import dev.projectalpha.player.CoreLibrary
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * `pa_player_android` channel of the app engine: `open` starts [PlayerActivity] and answers with the final engine
 * state (JSON) when it closes; `prewarmOsd` starts the OSD engine in advance; `takeLastPlayback` gives the state of a
 * playback whose answer was lost with the app's engine ([LastPlayback]); `chooseEngine` says whether Media3 or the
 * libmpv fallback plays a file ([EngineChooser], PLAY-AND-007).
 */
class PaPlayerAndroidPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, PluginRegistry.ActivityResultListener {
    private var channel: MethodChannel? = null
    private var appContext: android.content.Context? = null
    private var binding: ActivityPluginBinding? = null
    private var pending: MethodChannel.Result? = null

    override fun onAttachedToEngine(flutter: FlutterPlugin.FlutterPluginBinding) {
        // PLAY-AND-003 (ADR-0127): one core for Dart and Media3, so the player reads the app's network files
        // in-process; without libpa_frb.so the bindings keep libpa_ffi.so and files go through the proxy.
        CoreLibrary.preferAppCore()
        appContext = flutter.applicationContext
        channel = MethodChannel(flutter.binaryMessenger, "pa_player_android").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(flutter: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val activity = binding?.activity
        when (call.method) {
            "open" -> {
                if (activity == null) return result.error("no_activity", "the player needs an Activity", null)
                if (pending != null) return result.error("busy", "the player is already open", null)
                val request = call.argument<String>("request")
                if (PlayerActivity.parseRequest(request) == null) return result.error("invalid_argument", "bad request", null)
                pending = result
                LastPlayback.begin(activity, call.argument<String>("tag"))
                activity.startActivityForResult(
                    PlayerActivity.intent(
                        activity,
                        request!!,
                        call.argument<Boolean>("native_osd") ?: false,
                        call.argument<String>("osd_entrypoint") ?: PlayerActivity.DEFAULT_ENTRYPOINT,
                    ),
                    REQUEST_CODE,
                )
            }
            "takeLastPlayback" -> {
                val context = activity ?: return result.error("no_activity", "needs an Activity", null)
                result.success(LastPlayback.take(context))
            }
            "chooseEngine" -> {
                val context = appContext ?: return result.error("no_context", "the plugin is detached", null)
                val facts = call.argument<String>("facts") ?: return result.error("invalid_argument", "no facts", null)
                // The core call is quick (no I/O), but the decoder list is read once: off the main thread.
                Thread {
                    val answer = runCatching { EngineChooser.choose(context, facts) }
                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                        answer.fold(
                            { result.success(it) },
                            { result.error("choose_failed", it.message ?: it.toString(), null) },
                        )
                    }
                }.start()
            }
            "prewarmOsd" -> {
                val context = activity ?: return result.error("no_activity", "needs an Activity", null)
                OsdEngines.prewarm(context, call.argument<String>("osd_entrypoint") ?: PlayerActivity.DEFAULT_ENTRYPOINT)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val state = data?.getStringExtra(PlayerActivity.EXTRA_STATE).takeIf { resultCode == Activity.RESULT_OK }
        val answer = pending
        if (answer != null) {
            answer.success(state)
            binding?.activity?.let { LastPlayback.clear(it) }
        } else {
            // The engine that called `open` is gone (the activity was recreated): keep the state for the app.
            binding?.activity?.let { a -> state?.let { LastPlayback.save(a, it) } }
        }
        pending = null
        return true
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        binding?.removeActivityResultListener(this)
        binding = null
    }

    private companion object {
        const val REQUEST_CODE = 0x5041 // "PA"
    }
}
