// SPDX-License-Identifier: MPL-2.0
package app.kinolune.servers

import app.kinolune.servers.ServerNoticePlan.Found
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ServerNoticePlanTest {
    private val day = 24L * 60 * 60

    @Test
    fun theLanCheckNotifiesAboutANewServerOnce() {
        val found = listOf(
            Found("new-1", "Дача", needsSetup = true),
            Found("old-1", "Дом", needsSetup = false),
            Found("../x", "Bad", needsSetup = true),
            Found("new-1", "Дача", needsSetup = true),
        )
        val now = 1_000_000L
        val first = ServerNoticePlan.toNotify(found, emptyMap(), now)
        assertEquals(listOf("new-1"), first.map { it.id })
        assertEquals("kinolune://setup?server=new-1", ServerNoticePlan.setupLink(first[0].id))

        // The next run (15 min later) reads what this one wrote: nothing again.
        val written = ServerNoticePlan.withSeen(emptyMap(), first.map { it.id }, now)
        val seen = ServerNoticePlan.parseSeen(written)
        assertEquals(mapOf("new-1" to now), seen)
        assertTrue(ServerNoticePlan.toNotify(found, seen, now + 15 * 60).isEmpty())
        // A month later it is offered again.
        assertEquals(1, ServerNoticePlan.toNotify(found, seen, now + 30 * day).size)
    }

    @Test
    fun readsTheFilesOfTheAppAndTheAgent() {
        // As the app (Dart jsonEncode) and the desktop agent (serde) write it.
        val app = """{"v":1,"seen":{"a-1":100,"b_2":200}}"""
        assertEquals(mapOf("a-1" to 100L, "b_2" to 200L), ServerNoticePlan.parseSeen(app))
        assertEquals(emptyMap<String, Long>(), ServerNoticePlan.parseSeen("{broken"))
        assertEquals(emptyMap<String, Long>(), ServerNoticePlan.parseSeen(null))
        // Old entries are dropped on write.
        val json = ServerNoticePlan.withSeen(mapOf("old" to 0L), listOf("new"), 31 * day)
        assertEquals("""{"v":1,"seen":{"new":${31 * day}}}""", json)
    }

    @Test
    fun theSwitchAndTheLanguage() {
        assertTrue(ServerNoticePlan.enabled(null))
        assertTrue(ServerNoticePlan.enabled("""{"ui_locale":"ru"}"""))
        assertFalse(ServerNoticePlan.enabled("""{"server_notice_agent":"false"}"""))
        assertEquals("ru", ServerNoticePlan.locale("""{"ui_locale":"ru"}"""))
        assertEquals("uk", ServerNoticePlan.locale("""{"ui_locale":"uk-UA"}"""))
        assertNull(ServerNoticePlan.locale("{}"))
    }

    @Test
    fun notificationIdsAreStable() {
        assertEquals(ServerNoticePlan.notificationId("a"), ServerNoticePlan.notificationId("a"))
        assertTrue(ServerNoticePlan.notificationId("a") >= 0)
        assertTrue(ServerNoticePlan.notificationId("a") != ServerNoticePlan.notificationId("b"))
    }

    /** BUG-072: the user's other devices, by their TXT records. */
    @Test
    fun aDeviceToJoinIsToldAboutOnce() {
        // As pa-sync writes it.
        val alone = ServerNoticePlan.parseAlone("""{"device_id":"me","marks":["0a1b2c3d","ffffffff"],"v":1}""")!!
        assertEquals(ServerNoticePlan.Alone("me", setOf("0a1b2c3d", "ffffffff")), alone)
        assertNull(ServerNoticePlan.parseAlone(null))
        assertNull(ServerNoticePlan.parseAlone("{}"))

        fun device(vararg txt: Pair<String, String>) = ServerNoticePlan.device(txt.toMap()::get, "instance", alone)
        assertNull("this device", device("id" to "me", "fam" to "f-me"))
        assertNull("a join under way", device("id" to "x", "fam" to "f-x", "join" to "f-tv"))
        assertNull("no family", device("id" to "x"))
        assertNull(device("id" to "x", "fam" to "../x"))
        val tv = device("id" to "tv", "fam" to "f-tv", "name" to "ТВ", "src" to "12345678,0a1b2c3d")!!
        assertEquals(ServerNoticePlan.Device("f-tv", "ТВ", sameSource = true), tv)
        val pc = device("id" to "pc", "fam" to "f-tv", "name" to "PC", "src" to "12345678")!!
        assertFalse(pc.sameSource)
        assertEquals("instance", device("id" to "x", "fam" to "f-x")!!.name)

        val now = 1_000_000L
        // One family is one notice.
        val told = ServerNoticePlan.toTell(listOf(tv, pc), emptyMap(), now)!!
        assertEquals(ServerNoticePlan.Device("f-tv", "PC", sameSource = true), told)
        val seen = ServerNoticePlan.parseSeen(ServerNoticePlan.withSeen(emptyMap(), listOf(told.seenKey), now))
        assertEquals(mapOf("fam-f-tv" to now), seen)
        assertNull(ServerNoticePlan.toTell(listOf(tv, pc), seen, now + day))
    }

    @Test
    fun notNowKeepsDevicesQuiet() {
        val prefs = """{"family_offer_snoozed_until":"5000","ui_locale":"ru"}"""
        assertTrue(ServerNoticePlan.snoozed(prefs, 4_999))
        assertFalse(ServerNoticePlan.snoozed(prefs, 5_000))
        assertFalse(ServerNoticePlan.snoozed(null, 0))
    }
}
