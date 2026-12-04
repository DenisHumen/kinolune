// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player.flutter

import android.content.Context
import org.json.JSONObject

/**
 * Where the last playback stopped, kept on disk (PLAY-AND-003, ADR-0179). While [PlayerActivity] is in front, the
 * system may destroy the app's activity and its Flutter engine (low memory) or the whole process; then the `open` call
 * never gets its answer. The player writes its state here when it pauses and when it closes; a normal answer to
 * `open` clears it, and otherwise the app takes it on its next start (`takeLastPlayback`) and saves the position.
 */
internal object LastPlayback {
    private const val PREFS = "pa_player_android"
    private const val KEY_TAG = "last_tag"
    private const val KEY_STATE = "last_state"

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** A new playback of [tag] (the app's id of what plays; null: nothing to keep). */
    fun begin(context: Context, tag: String?) {
        val edit = prefs(context).edit().remove(KEY_STATE)
        if (tag == null) edit.remove(KEY_TAG) else edit.putString(KEY_TAG, tag)
        edit.apply()
    }

    /** The player's current state (engine state JSON). */
    fun save(context: Context, state: String) {
        val p = prefs(context)
        if (p.getString(KEY_TAG, null) == null) return
        p.edit().putString(KEY_STATE, state).apply()
    }

    /** The app got the answer: nothing to restore. */
    fun clear(context: Context) {
        prefs(context).edit().remove(KEY_TAG).remove(KEY_STATE).apply()
    }

    /** `{"tag": …, "state": {…}}` of a playback whose answer was lost, once; or null. */
    fun take(context: Context): String? {
        val p = prefs(context)
        val tag = p.getString(KEY_TAG, null)
        val state = p.getString(KEY_STATE, null)
        clear(context)
        if (tag == null || state == null) return null
        return try {
            JSONObject().put("tag", tag).put("state", JSONObject(state)).toString()
        } catch (_: org.json.JSONException) {
            null
        }
    }
}
