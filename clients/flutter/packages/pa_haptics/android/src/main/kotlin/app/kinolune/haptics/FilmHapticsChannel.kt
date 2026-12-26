// SPDX-License-Identifier: MPL-2.0
package app.kinolune.haptics

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** PLAY-023: channel `app.kinolune/haptics_film` (see `MethodChannelFilmHapticsBackend` in Dart). */
internal class FilmHapticsChannel(messenger: BinaryMessenger, context: Context) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "app.kinolune/haptics_film")
    private val player = FilmHapticsPlayer(context)
    private val surroundings = FilmHapticsSurroundings(
        context,
        onChange = { channel.invokeMethod("surroundings", it) },
        onHold = { channel.invokeMethod("hold", it) },
    )

    init {
        channel.setMethodCallHandler(this)
    }

    fun close() {
        channel.setMethodCallHandler(null)
        surroundings.stop()
        player.flush()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "supported" -> result.success(player.supported)
            "now" -> result.success(FilmHapticsPlayer.now())
            // The motor needs no getting ready.
            "start" -> result.success(null)
            "play" -> {
                player.play(
                    points = FilmHapticsWave.unpack(call.argument<DoubleArray>("points")),
                    hits = FilmHapticsWave.unpack(call.argument<DoubleArray>("hits")),
                    ends = call.argument<Boolean>("ends") == true,
                )
                result.success(null)
            }
            "flush", "stop" -> {
                player.flush()
                result.success(null)
            }
            "watch" -> {
                if (call.argument<Boolean>("on") == true) surroundings.start() else surroundings.stop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
