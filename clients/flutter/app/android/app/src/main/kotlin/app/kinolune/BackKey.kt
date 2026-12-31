// SPDX-License-Identifier: MPL-2.0
package app.kinolune

/**
 * Whether a release of «Back» is the system's to act on (BUG-625).
 *
 * Flutter gives a key back to the activity when no page took it, and does so for the press and for the release
 * apart. A page that closes on the press (the player) is gone by the release, nobody takes that, and Android goes
 * back once more. A release belongs to whoever took the press.
 */
class BackKey {
    private var pressed = false

    /** The activity got a press; [repeat] is the count of a held key, whose first press may have been taken. */
    fun down(repeat: Int) {
        if (repeat == 0) pressed = true
    }

    /** The activity got a release: true when its press came here too. */
    fun up(): Boolean = pressed.also { pressed = false }
}
