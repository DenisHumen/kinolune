// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import android.net.Uri
import android.os.SystemClock
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import dev.projectalpha.core.EngineException
import dev.projectalpha.core.EngineState
import dev.projectalpha.core.MediaSource
import dev.projectalpha.core.OpenRequest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

/**
 * QA-003: the Media3 column of the playback matrix. The same steps as the libmpv column
 * (`playback_matrix_libmpv_test.dart`): open, 10 s or the whole file, seek back, switch the tracks.
 *
 * Started by `tools/qa/playback/android.sh`, which puts the samples and `cases.json` into [DIR] and takes the
 * results; a red cell is judged by `matrix.py`, not here. Without them the test is skipped.
 *
 * A file may take the process down: each result is on disk before the next file, and the run started after a crash
 * goes on from there, with the crash as the result of the file that was playing.
 */
class PlaybackMatrixTest {
    private class Wrong(message: String) : Exception(message)

    @Test
    fun everySamplePlaysSeeksAndSwitchesTracks() {
        val list = File(DIR, "cases.json")
        assumeTrue("started by tools/qa/playback/android.sh", list.canRead())
        val cases = JSONArray(list.readText())
        val files = InstrumentationRegistry.getInstrumentation().targetContext.filesDir
        val finished = File(files, "matrix.part")
        val playing = File(files, "matrix.playing")

        fun finish(id: String, steps: JSONObject) {
            Log.i("MATRIX", "$id $steps")
            finished.appendText("${JSONObject().put("id", id).put("steps", steps)}\n")
            playing.delete()
        }
        if (playing.exists()) finish(playing.readText(), JSONObject().put("open", "the process crashed"))
        val done = if (finished.exists()) finished.readLines().map { JSONObject(it).getString("id") } else emptyList()
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            val id = case.getString("id")
            if (id in done) continue
            playing.writeText(id)
            finish(id, play(case))
        }
        val results = JSONArray(finished.readLines().map { JSONObject(it) })
        assertTrue("no cases", results.length() > 0)
        File(files, "matrix.json").writeText(
            JSONObject().put("platform", "android").put("engine", "media3").put("results", results).toString(),
        )
    }

    private fun play(case: JSONObject): JSONObject {
        val steps = JSONObject()
        val fails = case.optBoolean("fails")
        EngineUnderTest().use { under ->
            val engine = under.engine

            fun until(what: String, timeoutMs: Long = 20_000, done: (EngineState) -> Boolean): EngineState {
                val deadline = SystemClock.elapsedRealtime() + timeoutMs
                while (true) {
                    onMain { engine.publishPosition() }
                    val s = engine.state()
                    val error = s.error
                    if (error is EngineException.Unsupported && !fails) throw Wrong("not supported: ${error.message}")
                    if (error != null && !fails) throw Wrong("error: $error")
                    if (done(s)) return s
                    if (SystemClock.elapsedRealtime() > deadline) throw Wrong(what)
                    Thread.sleep(25)
                }
            }

            fun movesOn(after: String) {
                val from = engine.state().positionMs
                until("stands still after $after at $from ms") { it.completed || it.positionMs >= from + 300u }
            }

            // Far enough from the end for the next step, also when it was reached.
            fun rewind() {
                val duration = engine.state().durationMs
                val to = duration / 5u
                engine.seek(to)
                engine.play()
                until("seek to $to of $duration ms did not land") {
                    !it.completed && it.positionMs < duration * 3u / 5u && it.positionMs + 1_000u >= to
                }
            }

            fun step(name: String, run: () -> Boolean) {
                try {
                    steps.put(name, if (run()) "ok" else "-")
                } catch (w: Wrong) {
                    steps.put(name, w.message)
                    throw w
                }
            }

            try {
                step("open") {
                    val uri = Uri.fromFile(File(DIR, case.getString("path"))).toString()
                    engine.openMedia(OpenRequest(listOf(MediaSource(uri, null)), 0u, 0uL, true))
                    if (fails) {
                        until("no error for a broken file") { it.error != null }
                        return@step true
                    }
                    until("does not start") { it.loaded && (it.completed || it.positionMs > 0u) }
                    if (case.optBoolean("video")) {
                        until("no decoded picture") { onMain { engine.videoOutput() }.first > 0 }
                    }
                    val s = engine.state()
                    if (case.optInt("audio") > 0 && s.audioTrack == null) throw Wrong("no audio track is playable")
                    for ((key, tracks) in listOf("audio" to s.audioTracks, "subtitles" to s.subtitleTracks)) {
                        if (case.has(key) && tracks.size != case.getInt(key)) {
                            throw Wrong("$key tracks: ${tracks.size}, not ${case.getInt(key)}")
                        }
                    }
                    true
                }
                if (fails) return@use
                step("play") {
                    val s = until("stopped before 10 s or the end", 3 * TARGET_MS) {
                        it.completed || it.positionMs >= TARGET_MS.toULong()
                    }
                    val seconds = case.optDouble("seconds")
                    if (!seconds.isNaN() && s.positionMs.toLong() < minOf(TARGET_MS, (seconds * 1000).toLong() - 500)) {
                        throw Wrong("ended at ${s.positionMs} ms of $seconds s")
                    }
                    true
                }
                step("seek") {
                    if (engine.state().durationMs == 0uL) throw Wrong("no duration")
                    rewind()
                    movesOn("the seek")
                    true
                }
                step("tracks") {
                    val s = engine.state()
                    if (s.audioTracks.size < 2 && s.subtitleTracks.isEmpty()) return@step false
                    if (s.audioTracks.size > 1) {
                        rewind()
                        val other = s.audioTracks.first { it.id != s.audioTrack }.id
                        engine.setAudioTrack(other)
                        until("audio track $other is not selected") { it.audioTrack == other }
                        movesOn("audio track $other")
                    }
                    for (track in s.subtitleTracks) {
                        rewind()
                        engine.setSubtitleTrack(track.id)
                        until("subtitle track ${track.id} is not selected") { it.subtitleTrack == track.id }
                        movesOn("subtitle track ${track.id}")
                    }
                    true
                }
            } catch (_: Wrong) {
                // In [steps].
            }
        }
        if (fails) for (name in listOf("play", "seek", "tracks")) steps.put(name, "-")
        return steps
    }

    private companion object {
        const val DIR = "/data/local/tmp/pa-matrix"
        const val TARGET_MS = 10_000L
    }
}
