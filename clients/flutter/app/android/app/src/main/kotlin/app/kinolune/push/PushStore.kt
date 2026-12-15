// SPDX-License-Identifier: MPL-2.0
package app.kinolune.push

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * SUB-013: what the push channels left for the app — this device's push addresses (FCM token, UnifiedPush endpoint)
 * and the sealed pushes received while the app was closed. The app takes them (PushBridge), opens the pushes with
 * the family key in the core and shows them; nothing here can read them.
 */
object PushStore {
    private const val PREFS = "kinolune_push"
    private const val PENDING = "pending"
    private const val ADDRESSES = "addresses"
    private const val MAX_PENDING = 50

    /** Called with every new address while the app runs. */
    @Volatile var onAddress: ((String, String) -> Unit)? = null

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    @Synchronized
    fun addPending(context: Context, sealed: String) {
        val p = prefs(context)
        val list = JSONArray(p.getString(PENDING, "[]"))
        list.put(sealed)
        while (list.length() > MAX_PENDING) list.remove(0)
        p.edit().putString(PENDING, list.toString()).apply()
    }

    @Synchronized
    fun takePending(context: Context): List<String> {
        val p = prefs(context)
        val list = JSONArray(p.getString(PENDING, "[]"))
        p.edit().putString(PENDING, "[]").apply()
        return (0 until list.length()).map { list.getString(it) }
    }

    @Synchronized
    fun setAddress(context: Context, platform: String, token: String?) {
        val p = prefs(context)
        val all = JSONObject(p.getString(ADDRESSES, "{}") ?: "{}")
        if (token == null) all.remove(platform) else all.put(platform, token)
        p.edit().putString(ADDRESSES, all.toString()).apply()
        if (token != null) onAddress?.invoke(platform, token)
    }

    fun addresses(context: Context): Map<String, String> {
        val all = JSONObject(prefs(context).getString(ADDRESSES, "{}") ?: "{}")
        return all.keys().asSequence().associateWith { all.getString(it) }
    }

    /** Settings the FCM service reads in a process started by a push (no Dart then). */
    fun putFcmOptions(context: Context, options: Map<String, String>) {
        prefs(context).edit().putString("fcm", JSONObject(options).toString()).apply()
    }

    fun fcmOptions(context: Context): Map<String, String>? {
        val raw = prefs(context).getString("fcm", null) ?: return null
        val o = JSONObject(raw)
        return o.keys().asSequence().associateWith { o.getString(it) }
    }
}
