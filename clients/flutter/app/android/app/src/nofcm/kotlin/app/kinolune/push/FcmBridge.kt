// SPDX-License-Identifier: MPL-2.0
package app.kinolune.push

import android.content.Context

/** Builds without Google services (F-Droid, `--dart-define=KINOLUNE_FCM=false`): no FCM; UnifiedPush still works. */
object FcmBridge {
    const val available = false

    fun register(context: Context, options: Map<String, String>) {}
}
