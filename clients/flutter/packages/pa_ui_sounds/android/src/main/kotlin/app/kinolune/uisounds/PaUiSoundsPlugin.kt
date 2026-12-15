// SPDX-License-Identifier: MPL-2.0
package app.kinolune.uisounds

import android.content.Context
import android.media.AudioAttributes
import android.media.SoundPool
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * UI-065: interface sounds on TV. Channel `app.kinolune/ui_sounds`:
 * - `load {sound: [asset, …]}` → loads every file into a [SoundPool] once
 *   (low latency: decoded PCM in memory);
 * - `play {sound, variant}` → true when something was played.
 *
 * Sonification usage, so the sounds follow the system volume of interface
 * sounds and never take audio focus (no ducking of other audio). The system
 * switch «Sound effects» / «System sounds» (`SOUND_EFFECTS_ENABLED`) is
 * honoured: off → nothing plays.
 */
class PaUiSoundsPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var context: Context? = null
    private var pool: SoundPool? = null

    /** Sound name → SoundPool ids of its variants. */
    private val ids = HashMap<String, List<Int>>()
    private val ready = HashSet<Int>()

    /** A sound asked for before its file was decoded, with the time asked. */
    private var waiting: Pair<Int, Long>? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "app.kinolune/ui_sounds").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        pool?.release()
        pool = null
        ids.clear()
        ready.clear()
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "load" -> {
                @Suppress("UNCHECKED_CAST")
                val sounds = call.arguments as? Map<String, List<String>>
                if (sounds == null) {
                    result.error("bad-args", "load needs {sound: [asset]}", null)
                    return
                }
                result.success(load(sounds))
            }
            "play" -> {
                val sound = call.argument<String>("sound") ?: ""
                val variant = call.argument<Int>("variant") ?: 0
                result.success(play(sound, variant))
            }
            else -> result.notImplemented()
        }
    }

    private fun load(sounds: Map<String, List<String>>): Boolean {
        val ctx = context ?: return false
        if (pool != null) return true
        val p = SoundPool.Builder()
            .setMaxStreams(3)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
            .build()
        p.setOnLoadCompleteListener { pool, id, status ->
            if (status != 0) return@setOnLoadCompleteListener
            ready.add(id)
            val w = waiting
            if (w != null && w.first == id) {
                waiting = null
                // Late by more than a moment: the sound no longer belongs
                // to what the user did.
                if (SystemClock.uptimeMillis() - w.second < 400) {
                    pool.play(id, 1f, 1f, 1, 0, 1f)
                }
            }
        }
        pool = p
        val loader = FlutterInjector.instance().flutterLoader()
        for ((name, assets) in sounds) {
            val list = ArrayList<Int>()
            for (asset in assets) {
                val key = loader.getLookupKeyForAsset(asset, "pa_ui_sounds")
                val id = try {
                    // WAV is stored uncompressed in the APK: a file descriptor.
                    ctx.assets.openFd(key).use { p.load(it, 1) }
                } catch (e: Exception) {
                    loadCopy(ctx, p, key)
                }
                if (id > 0) list.add(id)
            }
            ids[name] = list
        }
        return true
    }

    /** A compressed asset has no file descriptor: copy it to the cache. */
    private fun loadCopy(ctx: Context, p: SoundPool, key: String): Int = try {
        val file = File(ctx.cacheDir, "ui_sounds/" + key.substringAfterLast('/'))
        file.parentFile?.mkdirs()
        ctx.assets.open(key).use { input -> file.outputStream().use { input.copyTo(it) } }
        p.load(file.path, 1)
    } catch (e: Exception) {
        Log.w(TAG, "cannot load $key: ${e.message}")
        0
    }

    private fun play(sound: String, variant: Int): Boolean {
        val ctx = context ?: return false
        val p = pool ?: return false
        val enabled = Settings.System.getInt(
            ctx.contentResolver,
            Settings.System.SOUND_EFFECTS_ENABLED,
            1,
        ) != 0
        if (!enabled) return false
        val list = ids[sound] ?: return false
        if (list.isEmpty()) return false
        val id = list[variant.coerceIn(0, list.size - 1)]
        if (id !in ready) {
            waiting = id to SystemClock.uptimeMillis()
            return false
        }
        return p.play(id, 1f, 1f, 1, 0, 1f) != 0
    }

    private companion object {
        const val TAG = "PaUiSounds"
    }
}
