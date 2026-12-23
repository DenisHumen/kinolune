// SPDX-License-Identifier: MPL-2.0
package dev.projectalpha.player

import java.util.concurrent.atomic.AtomicReference

/**
 * The newest request of a producer for a slower consumer on another thread: a request that was not started yet is
 * replaced, not queued (BUG-255). [put] returns true when the consumer has to be woken up to [take] it.
 */
internal class Newest<T : Any> {
    private val slot = AtomicReference<T?>()

    fun put(value: T): Boolean = slot.getAndSet(value) == null

    fun take(): T? = slot.getAndSet(null)

    fun clear() = slot.set(null)
}

/**
 * Pictures rendered for released video frames, oldest first, waiting for the vsync that presents their frame. At most
 * [max]: a stalled UI must not pile them up. A picture dropped for that is handed to the next frame when that frame
 * only repeats it, so the picture on screen is never an old one (BUG-255). Not thread-safe.
 */
internal class PictureQueue<P : Any>(private val max: Int) {
    /** [picture] null: the same picture as for the frame before. */
    class Entry<P : Any>(val releaseNs: Long, val timeMs: Long, val picture: P?)

    private val entries = ArrayDeque<Entry<P>>()

    val isEmpty: Boolean get() = entries.isEmpty()

    fun add(entry: Entry<P>) {
        entries.addLast(entry)
        while (entries.size > max) {
            val dropped = entries.removeFirst()
            val next = entries.first()
            if (dropped.picture != null && next.picture == null) {
                entries[0] = Entry(next.releaseNs, next.timeMs, dropped.picture)
            }
        }
    }

    /**
     * Removes the frames on screen when a draw is presented at [presentNs] ([AssMath.due]). Null: none is due. The
     * result has the time of the last of them and the newest picture among them, null when the shown one stays.
     */
    fun takeDue(presentNs: Long): Entry<P>? {
        var last: Entry<P>? = null
        var picture: P? = null
        repeat(AssMath.due(entries.map { it.releaseNs }, presentNs) + 1) {
            val e = entries.removeFirst()
            last = e
            picture = e.picture ?: picture
        }
        return last?.let { Entry(it.releaseNs, it.timeMs, picture) }
    }

    fun clear() = entries.clear()
}
