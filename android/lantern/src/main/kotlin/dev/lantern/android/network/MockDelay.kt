//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import java.io.IOException
import java.io.InterruptedIOException
import kotlin.math.ceil

/**
 * Waits out a mock rule's delay on the calling thread — the HTTP stacks Lantern hooks into
 * are blocking — while staying cancellable: the app cancelling the request ends the wait
 * within [POLL_INTERVAL_MILLIS].
 *
 * Polling, rather than a callback, because neither OkHttp's `Call.cancel()` nor
 * `HttpURLConnection.disconnect()` notifies an interceptor; both only flip a flag that can be read.
 */
internal object MockDelay {
    private const val POLL_INTERVAL_MILLIS = 20L

    /**
     * @throws IOException when [isCancelled] turns true before [seconds] passed — what the
     *   HTTP stack would throw for a cancelled request.
     * @throws InterruptedIOException when the thread is interrupted.
     */
    fun await(seconds: Double, isCancelled: () -> Boolean) {
        val deadline = System.nanoTime() + (seconds * NANOS_PER_SECOND).toLong()
        while (true) {
            if (isCancelled()) throw IOException("Canceled")
            val remainingNanos = deadline - System.nanoTime()
            if (remainingNanos <= 0) return
            val pause = minOf(POLL_INTERVAL_MILLIS, ceil(remainingNanos / NANOS_PER_MILLI).toLong())
            try {
                Thread.sleep(pause)
            } catch (interrupted: InterruptedException) {
                Thread.currentThread().interrupt()
                throw InterruptedIOException("Interrupted while waiting out a mock's delay").apply { initCause(interrupted) }
            }
        }
    }

    private const val NANOS_PER_SECOND = 1_000_000_000.0
    private const val NANOS_PER_MILLI = 1_000_000.0
}
