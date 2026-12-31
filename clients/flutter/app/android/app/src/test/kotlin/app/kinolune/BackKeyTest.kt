// SPDX-License-Identifier: MPL-2.0
package app.kinolune

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BackKeyTest {
    private val key = BackKey()

    @Test
    fun aWholePressGoesToTheSystemEveryTime() {
        repeat(2) {
            key.down(0)
            assertTrue(key.up())
        }
    }

    @Test
    fun aReleaseWhosePressAPageTookGoesNowhere() {
        assertFalse(key.up())
        key.down(0)
        assertTrue(key.up())
        assertFalse(key.up())
    }

    @Test
    fun theRepeatsOfAHeldKeyAreNoPress() {
        key.down(1)
        key.down(2)
        assertFalse(key.up())
    }

    @Test
    fun aHoldFromItsFirstPressIsOnePress() {
        key.down(0)
        key.down(1)
        assertTrue(key.up())
    }
}
