// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** BUG-255: a device slower than the video shows the newest subtitle picture, not the oldest one in a queue. */
class AssQueueTest {
    private fun entry(frame: Int, picture: String?) = PictureQueue.Entry(frame * 40L, frame * 40L, picture)

    @Test
    fun aRequestNotStartedYetIsReplaced() {
        val newest = Newest<Int>()
        assertTrue("wake the consumer", newest.put(1))
        assertFalse("already woken", newest.put(2))
        assertFalse(newest.put(3))
        assertEquals(3, newest.take())
        assertNull(newest.take())
        assertTrue("taken: wake again", newest.put(4))
        newest.clear()
        assertTrue(newest.put(5))
    }

    @Test
    fun theNewestDuePictureGoesUp() {
        val q = PictureQueue<String>(8)
        for ((frame, picture) in listOf(1 to "a", 2 to "b", 3 to null, 4 to "c")) q.add(entry(frame, picture))
        assertNull("nothing due yet", q.takeDue(39))
        val due = q.takeDue(3 * 40L)!!
        assertEquals("b", due.picture)
        assertEquals(120L, due.timeMs)
        assertFalse(q.isEmpty)
        assertEquals("c", q.takeDue(1_000)!!.picture)
        assertTrue(q.isEmpty)
    }

    @Test
    fun repeatedFramesKeepThePictureOnScreen() {
        val q = PictureQueue<String>(8)
        q.add(entry(1, null))
        val due = q.takeDue(40)!!
        assertNull(due.picture)
        assertEquals(40L, due.timeMs)
    }

    @Test
    fun anOverflowKeepsThePictureOfTheFramesThatRepeatIt() {
        val q = PictureQueue<String>(2)
        q.add(entry(1, "old"))
        q.add(entry(2, "new"))
        q.add(entry(3, null))
        q.add(entry(4, null))
        assertEquals("new", q.takeDue(3 * 40L)!!.picture)
        assertNull(q.takeDue(4 * 40L)!!.picture)
    }

    @Test
    fun anOverflowDropsAPictureTheNextFrameReplaces() {
        val q = PictureQueue<String>(1)
        q.add(entry(1, "old"))
        q.add(entry(2, "new"))
        assertEquals("new", q.takeDue(80)!!.picture)
    }
}
