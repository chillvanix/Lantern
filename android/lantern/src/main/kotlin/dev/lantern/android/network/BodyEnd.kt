//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import java.io.IOException
import kotlin.time.Instant
import kotlin.uuid.Uuid

/** How the app's reading of a response body ended, which is when its transaction ends. */
internal sealed interface BodyEnd {
    /** The last byte was read. */
    data object Exhausted : BodyEnd

    /** The app closed the body before its end: it had what it wanted, or it gave up. */
    data object ClosedEarly : BodyEnd

    data class Failed(val error: IOException) : BodyEnd
}

/**
 * Ends a transaction the way reading its response body ended.
 *
 * @param expectedSize the size the response announced (`-1` when unknown): a body closed
 *   early is recorded with that size, so a host shows it as cut rather than complete.
 * @param wasCancelled whether the app cancelled the request, which turns any early end into
 *   [NetworkRecorder.CANCELLED].
 * @param endDate when the transaction ended: now, unless the reading was over long before
 *   Lantern learnt of it.
 */
internal fun NetworkRecorder.finishReading(
    id: Uuid,
    capture: BodyCapture,
    contentType: String?,
    expectedSize: Long,
    end: BodyEnd,
    wasCancelled: Boolean,
    endDate: Instant = now(),
) {
    val failure = when (end) {
        BodyEnd.Exhausted -> null
        BodyEnd.ClosedEarly -> if (wasCancelled) NetworkRecorder.CANCELLED else null
        is BodyEnd.Failed -> describeFailure(end.error, wasCancelled)
    }
    val announced = if (end == BodyEnd.Exhausted) -1 else expectedSize
    finish(id, capture.toHttpBody(contentType, announced), failure, endDate)
}

/** What a failed request is recorded with: [NetworkRecorder.CANCELLED] when the app cancelled it, as on iOS. */
internal fun describeFailure(error: Exception, wasCancelled: Boolean): String =
    if (wasCancelled) NetworkRecorder.CANCELLED else error.message ?: error.javaClass.simpleName
