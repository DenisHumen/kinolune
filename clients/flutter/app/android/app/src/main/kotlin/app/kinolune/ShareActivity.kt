// SPDX-License-Identifier: MPL-2.0
package app.kinolune

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * «Поделиться → Kinolune» lands here and goes on to the window that is already open (BUG-464).
 *
 * A gallery starts the share as a new document in a new task. Sent straight to [MainActivity] it opened one more
 * Kinolune window with every share, and all of them stand on the one engine of the process (ADR-0068). This screen
 * shows nothing: it brings [MainActivity] forward in its own task and is gone. `singleTask` on [MainActivity] would
 * do the same, but Google Play loses a purchase when the buyer leaves for the bank's app and comes back.
 */
class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The right to read the files ends with this screen, so it is passed on with them.
        startActivity(
            Intent(intent)
                .setClass(this, MainActivity::class.java)
                .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION),
        )
        finish()
    }
}
