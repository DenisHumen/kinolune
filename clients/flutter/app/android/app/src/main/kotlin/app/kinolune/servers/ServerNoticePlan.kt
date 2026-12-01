// SPDX-License-Identifier: MPL-2.0
package app.kinolune.servers

/**
 * What the Android LAN check (SRV-023, ADR-NNNN) decides, without Android: which of the servers it found get a
 * notification, and the files it shares with the app — `preferences.json` (the switch, the UI language) and
 * `server-notices.json` (servers already shown, `{"v":1,"seen":{"<id>":<unix s>}}`, also written by the app and
 * the desktop agent). Ids are `[A-Za-z0-9_-]{1,64}`, so the small JSON here is read with patterns.
 */
object ServerNoticePlan {
    /** Preference key of the switch; `"false"` = off. */
    const val PREF_ENABLED = "server_notice_agent"

    /** File of the shown servers. */
    const val SEEN_FILE = "server-notices.json"

    /** File of the app's preferences. */
    const val PREFS_FILE = "preferences.json"

    /** A shown server is offered again after 30 days. */
    const val KEEP_SECONDS = 30L * 24 * 60 * 60

    /** A server of `_projectalpha._tcp` as NSD resolved it. */
    data class Found(val id: String, val name: String, val needsSetup: Boolean)

    private val validId = Regex("^[A-Za-z0-9_-]{1,64}$")
    private val seenBlock = Regex("\"seen\"\\s*:\\s*\\{([^}]*)\\}")
    private val seenEntry = Regex("\"([A-Za-z0-9_-]{1,64})\"\\s*:\\s*(\\d+)")

    fun validId(id: String): Boolean = validId.matches(id)

    /** The switch in `preferences.json`; on when the file or key is missing. */
    fun enabled(prefsJson: String?): Boolean =
        prefsJson == null || !Regex("\"$PREF_ENABLED\"\\s*:\\s*\"false\"").containsMatchIn(prefsJson)

    /** The app's UI language (`ru`, `uk`, `en`), or null for the system's. */
    fun locale(prefsJson: String?): String? =
        prefsJson?.let { Regex("\"ui_locale\"\\s*:\\s*\"([A-Za-z_-]{2,16})\"").find(it)?.groupValues?.get(1) }
            ?.substringBefore('-')?.substringBefore('_')?.lowercase()

    /** Server id → when shown (unix seconds). */
    fun parseSeen(json: String?): Map<String, Long> {
        val block = json?.let { seenBlock.find(it)?.groupValues?.get(1) } ?: return emptyMap()
        return seenEntry.findAll(block).associate { it.groupValues[1] to it.groupValues[2].toLong() }
    }

    /** The servers to notify about: waiting to be set up, valid id, not shown within [KEEP_SECONDS]. */
    fun toNotify(found: Collection<Found>, seen: Map<String, Long>, nowSeconds: Long): List<Found> =
        found.filter { it.needsSetup && validId(it.id) }
            .filter { s -> seen[s.id]?.let { nowSeconds - it >= KEEP_SECONDS } ?: true }
            .distinctBy { it.id }

    /** `server-notices.json` with [ids] shown at [nowSeconds] and old entries dropped. */
    fun withSeen(seen: Map<String, Long>, ids: Collection<String>, nowSeconds: Long): String {
        val kept = seen.filter { nowSeconds - it.value < KEEP_SECONDS } + ids.associateWith { nowSeconds }
        return kept.entries.joinToString(",", prefix = "{\"v\":1,\"seen\":{", postfix = "}}") { (id, at) ->
            "\"$id\":$at"
        }
    }

    /** The link a tap opens: only the id, the app finds the server on the LAN itself. */
    fun setupLink(id: String): String = "kinolune://setup?server=$id"

    /** Stable 31-bit notification id of a server. */
    fun notificationId(id: String): Int {
        var h = 0x811c9dc5.toInt()
        for (b in id.toByteArray()) {
            h = (h xor (b.toInt() and 0xff)) * 0x01000193
        }
        return h and 0x7fffffff
    }
}
