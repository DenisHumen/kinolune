// SPDX-License-Identifier: MPL-2.0
package app.kinolune.servers

/**
 * What the Android LAN check (SRV-023, ADR-0192) decides, without Android: which of the servers it found get a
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

    /** Preference key: until when (unix ms) «Не сейчас» keeps other devices quiet (BUG-072). */
    const val PREF_SNOOZED = "family_offer_snoozed_until"

    /** The app's sync keeps it only while this device is not joined with others (BUG-072, pa-sync). */
    const val ALONE_FILE = "sync/alone.json"

    /** Opens Home, where the card joins the devices. */
    const val JOIN_LINK = "kinolune://family/join"

    /** This device while it is alone: its id and the marks of its network sources (ADR-0239). */
    data class Alone(val deviceId: String, val marks: Set<String>)

    /** The user's device that can be joined; [familyId] keys the notice. */
    data class Device(val familyId: String, val name: String, val sameSource: Boolean) {
        val seenKey: String get() = "fam-$familyId"
    }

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

    /** `sync/alone.json`; null once this device is joined. */
    fun parseAlone(json: String?): Alone? {
        val id = json?.let { Regex("\"device_id\"\\s*:\\s*\"([A-Za-z0-9_-]{1,128})\"").find(it) } ?: return null
        val marks = Regex("\"marks\"\\s*:\\s*\\[([^\\]]*)\\]").find(json)?.groupValues?.get(1).orEmpty()
        return Alone(id.groupValues[1], Regex("[0-9a-f]{8}").findAll(marks).map { it.value }.toSet())
    }

    fun snoozed(prefsJson: String?, nowMs: Long): Boolean =
        prefsJson?.let { Regex("\"$PREF_SNOOZED\"\\s*:\\s*\"(\\d{1,18})\"").find(it) }
            ?.let { it.groupValues[1].toLong() > nowMs } ?: false

    /**
     * The device of a `_alpha-pair._tcp` or `_alpha-sync._tcp` service by its TXT record: a lone device's offer, a
     * family's answer or a family's device. Null for this device itself and for the steps of a join (SYNC-015).
     */
    fun device(txt: (String) -> String?, instance: String, alone: Alone): Device? {
        val family = txt("fam")?.takeIf(::validId) ?: return null
        if (txt("id") == alone.deviceId || listOf("join", "for", "ack").any { txt(it) != null }) return null
        return Device(
            familyId = family,
            name = txt("name")?.takeIf { it.isNotBlank() } ?: instance,
            sameSource = txt("src")?.split(',')?.any { it in alone.marks } ?: false,
        )
    }

    /** The one device to tell about now, a family once within [KEEP_SECONDS]; null when all were shown. */
    fun toTell(found: Collection<Device>, seen: Map<String, Long>, nowSeconds: Long): Device? =
        found.groupBy { it.familyId }.toSortedMap().values
            .map { family -> family.minBy { it.name }.copy(sameSource = family.any { it.sameSource }) }
            .firstOrNull { d -> seen[d.seenKey]?.let { nowSeconds - it >= KEEP_SECONDS } ?: true }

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
