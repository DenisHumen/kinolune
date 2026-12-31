// SPDX-License-Identifier: MPL-2.0
package app.kinolune

import android.app.Application
import android.util.Log
import androidx.work.Configuration

/**
 * Settings of WorkManager (BUG-605). It keeps its jobs in a database of its own, opened in every start of the
 * app; without a handler here a full disk ends the process there. Background downloads and server notices then
 * wait for the next start with free space; the app itself goes on.
 */
class KinoluneApplication :
    Application(),
    Configuration.Provider {
    override val workManagerConfiguration: Configuration
        get() =
            Configuration
                .Builder()
                .setInitializationExceptionHandler { Log.w(TAG, "No background work", it) }
                .setSchedulingExceptionHandler { Log.w(TAG, "Background work is not scheduled", it) }
                .build()

    private companion object {
        const val TAG = "KinoluneApplication"
    }
}
