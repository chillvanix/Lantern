//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

import android.os.Process
import android.os.SystemClock
import kotlin.time.Instant

/** The process's start, as the Swift SDK's `ProcessClock.launchDate`. */
internal object ProcessClock {
    /** When this process started, as wall-clock time: Android records it on the monotonic clock. */
    fun start(): Instant {
        val sinceStart = SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime()
        return Instant.fromEpochMilliseconds(System.currentTimeMillis() - sinceStart)
    }
}
