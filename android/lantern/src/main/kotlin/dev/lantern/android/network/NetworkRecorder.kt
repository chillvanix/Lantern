//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.android.support.ChangeBuffer
import dev.lantern.protocol.HttpBody
import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.HttpTransaction
import kotlin.time.Clock
import kotlin.time.DurationUnit
import kotlin.time.Instant
import kotlin.uuid.Uuid

/**
 * Turns the requests the app makes into [HttpTransaction]s: the Kotlin twin of the Swift
 * SDK's `NetworkRecorder`, with the same limits.
 *
 * The HTTP stacks' hooks (an OkHttp interceptor, a wrapped `HttpURLConnection`) call it
 * synchronously, from whatever thread performs the request; [transactions] is the
 * thread-safe hand-off to the network plugin.
 *
 * A transaction moves through `begin` → `receive` → `finish` (or `finishHop`, for a redirect
 * the HTTP stack followed). Each step replaces the transaction in [transactions], so a host
 * sees it `pending` first and then once more when it ends.
 */
internal class NetworkRecorder(
    /** How much of each request and response body is kept; the rest is only counted. */
    val maximumBodySize: Int = DEFAULT_MAXIMUM_BODY_SIZE,
    redactedHeaders: Set<String> = DEFAULT_REDACTED_HEADERS,
    private val clock: Clock = Clock.System,
) {
    private val redactedNames: Set<String> = redactedHeaders.mapTo(HashSet()) { it.lowercase() }

    /**
     * Up to 1,000 requests or 64 MiB of captured bodies, whichever comes first: an
     * image-heavy app must not grow the debug buffer into gigabytes.
     */
    val transactions: ChangeBuffer<Uuid, HttpTransaction> = ChangeBuffer(
        capacity = MAXIMUM_TRANSACTIONS,
        maximumCost = MAXIMUM_BODY_BYTES,
        key = { it.id },
        cost = { it.requestBody.capturedSize + it.responseBody.capturedSize + TRANSACTION_OVERHEAD },
    )

    fun now(): Instant = clock.now()

    /**
     * Lists a request that is about to go out (or to be answered by [mockRuleId]).
     *
     * @return the transaction's id, for the calls that follow.
     */
    fun begin(
        method: String,
        url: String,
        headers: Iterable<Pair<String, String>>,
        mockRuleId: Uuid? = null,
        startDate: Instant = now(),
    ): Uuid {
        val transaction = HttpTransaction(
            id = Uuid.random(),
            startDate = startDate,
            url = url,
            method = method,
            requestHeaders = redacted(headers),
            mockRuleId = mockRuleId,
        )
        transactions.upsert(transaction)
        return transaction.id
    }

    /** The request body, once it has streamed past: it is captured as it goes out, not before. */
    fun recordRequestBody(id: Uuid, body: HttpBody?) {
        if (body == null) return
        transactions.update(id) { it.copy(requestBody = body) }
    }

    /**
     * The response's status and headers arrived.
     *
     * @param finalUrl where the response came from, for HTTP stacks that follow redirects out
     *   of sight. When it differs from the request's URL it is kept as a header — the same
     *   convention the Swift SDK uses — because the transaction keeps the URL the app asked for.
     */
    fun receive(id: Uuid, statusCode: Int, headers: Iterable<Pair<String, String>>, finalUrl: String? = null) {
        val responseHeaders = redacted(headers)
        transactions.update(id) { transaction ->
            val followed = if (finalUrl != null && finalUrl != transaction.url) listOf(HttpHeader(FINAL_URL_HEADER, finalUrl)) else emptyList()
            transaction.copy(statusCode = statusCode, responseHeaders = responseHeaders + followed)
        }
    }

    /**
     * The request ended: with its response body (`null` when there was none), or with [failure].
     * [CANCELLED] marks a request the app cancelled, as on iOS.
     */
    fun finish(id: Uuid, body: HttpBody?, failure: String? = null, endDate: Instant = now()) {
        transactions.update(id) { transaction ->
            transaction.copy(
                state = if (failure == null) HttpTransaction.State.Completed else HttpTransaction.State.Failed,
                errorDescription = failure,
                responseBody = body,
                duration = secondsBetween(transaction.startDate, endDate),
            )
        }
    }

    /**
     * One hop of a request the HTTP stack repeated by itself — a redirect it followed, or a
     * retry after an authentication challenge. The hop ended successfully; the next one is a
     * transaction of its own.
     *
     * @param redirectedTo where a followed redirect went; `null` for a retry of the same request.
     */
    fun finishHop(id: Uuid, redirectedTo: String?, endDate: Instant) {
        transactions.update(id) { transaction ->
            transaction.copy(
                state = HttpTransaction.State.Completed,
                errorDescription = null,
                redirectedTo = redirectedTo,
                duration = secondsBetween(transaction.startDate, endDate),
            )
        }
    }

    private fun redacted(headers: Iterable<Pair<String, String>>): List<HttpHeader> = headers.map { (name, value) ->
        HttpHeader(name, if (name.lowercase() in redactedNames) HttpHeader.REDACTED_VALUE else value)
    }

    private fun secondsBetween(start: Instant, end: Instant): Double = (end - start).toDouble(DurationUnit.SECONDS).coerceAtLeast(0.0)

    companion object {
        /** 1 MiB, as on iOS: enough for any JSON response, small enough to send at once. */
        const val DEFAULT_MAXIMUM_BODY_SIZE: Int = 1024 * 1024

        /** Secrets a screenshot of the host shouldn't show; the same list as the Swift SDK's. */
        val DEFAULT_REDACTED_HEADERS: Set<String> = setOf("Authorization", "Proxy-Authorization", "Cookie", "Set-Cookie", "X-API-Key")

        /** What a request the app cancelled is recorded with: URLError.cancelled's description on iOS. */
        const val CANCELLED: String = "cancelled"

        /** Names the URL a response really came from when a redirect was followed out of sight. */
        const val FINAL_URL_HEADER: String = "X-Lantern-Final-URL"

        const val MAXIMUM_TRANSACTIONS: Int = 1_000
        const val MAXIMUM_BODY_BYTES: Long = 64L * 1024 * 1024

        /** What a transaction's URL, headers and fields weigh, roughly, next to its bodies. */
        private const val TRANSACTION_OVERHEAD = 1_024L
    }
}

private val HttpBody?.capturedSize: Long get() = this?.data?.size?.toLong() ?: 0L
