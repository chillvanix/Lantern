//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.okhttp

import dev.lantern.android.network.BodyCapture
import dev.lantern.android.network.MockDelay
import dev.lantern.android.network.NetworkCapture
import dev.lantern.android.network.NetworkRecorder
import dev.lantern.android.network.ResponseMocks
import dev.lantern.android.network.describeFailure
import dev.lantern.android.network.finishReading
import dev.lantern.protocol.HttpBody
import dev.lantern.protocol.MockRule
import java.io.IOException
import kotlin.time.Instant
import kotlin.uuid.Uuid
import okhttp3.Headers
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody

/**
 * Lantern in an OkHttp client (and so in Ktor's OkHttp engine and in Retrofit): records every
 * call, and answers it from a host's mock rule instead of the network when one matches.
 *
 * It is an *application* interceptor, the only kind that may answer without calling
 * `proceed`: mocks need that. It sees the request as the app made it and the response as the
 * app gets it — decompressed, after redirects — just as `URLProtocol` does on iOS.
 *
 * Redirects and authentication retries happen below it, inside OkHttp. They come back on the
 * response as its chain of `priorResponse`s, and each hop is recorded as a transaction of its
 * own, the first with the app's own request, so the list reads as on iOS: `302 → 200`, with
 * `redirectedTo` on the 302. A hop has no response body: OkHttp discards it before Lantern
 * sees the chain (iOS records it). A mock rule answers the request the app made; a 3xx it returns
 * is delivered as is, not followed — what the rule asked the app to get, as on iOS.
 *
 * Timing comes from the call itself (start to last body byte) and from OkHttp's own response
 * timestamps for hops, not from an `EventListener`: the protocol carries a start date and a
 * duration only, and an OkHttp client has a single listener slot, which is the app's.
 */
internal class LanternInterceptor(private val capture: NetworkCapture) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        if (!capture.isRecording) return chain.proceed(request)
        val rule = capture.mocks.match(request.method, request.url.toString())
        return Exchange(chain, capture.recorder).run(rule)
    }

    /** One call, from its request to the end of its response body. */
    private class Exchange(private val chain: Interceptor.Chain, private val recorder: NetworkRecorder) {
        private val request: Request = chain.request()
        private val requestBody = request.body?.let { CapturingRequestBody(it, recorder.maximumBodySize) }
        private val isCancelled: Boolean get() = chain.call().isCanceled()

        fun run(rule: MockRule?): Response {
            val id = recorder.begin(request.method, request.url.toString(), request.recordedHeaders(), rule?.id)
            return try {
                if (rule != null) answer(id, rule) else proceed(id)
            } catch (error: Exception) {
                // Not only IOException: an interceptor below Lantern, or a body that can't be
                // written again, may throw anything, and the row must not stay pending.
                recordUnsentBody(id)
                recorder.finish(id, body = null, failure = describeFailure(error, isCancelled))
                throw error
            }
        }

        private fun proceed(id: Uuid): Response {
            val outgoing = if (requestBody == null) request else request.newBuilder().method(request.method, requestBody).build()
            val response = chain.proceed(outgoing)
            val lastHop = recordHops(id, response)
            recorder.recordRequestBody(lastHop, bodySentWith(response.request))
            recorder.receive(lastHop, response.code, response.headers.pairs())
            return recordBody(lastHop, response)
        }

        /** Plays a rule back without touching the network: the same response a server would give. */
        private fun answer(id: Uuid, rule: MockRule): Response {
            recordUnsentBody(id)
            val sentAt = System.currentTimeMillis()
            MockDelay.await(rule.delay) { isCancelled }
            if (isCancelled) throw IOException("Canceled")

            val headers = mockHeaders(rule)
            val contentType = headers["Content-Type"]
            val body = rule.body.toByteArray()
            recorder.receive(id, rule.statusCode, headers.pairs())
            recorder.finish(id, BodyCapture.of(body, recorder.maximumBodySize).toHttpBody(contentType))
            return Response.Builder()
                .request(request)
                .protocol(Protocol.HTTP_1_1)
                .code(rule.statusCode)
                .message("")
                .headers(headers)
                .body(body.toResponseBody(contentType?.toMediaTypeOrNull()))
                .sentRequestAtMillis(sentAt)
                .receivedResponseAtMillis(System.currentTimeMillis())
                .build()
        }

        /**
         * Records the hops OkHttp made by itself before [response], each as its own
         * transaction, and returns the id of the one [response] belongs to.
         */
        private fun recordHops(firstId: Uuid, response: Response): Uuid {
            val hops = generateSequence(response.priorResponse) { it.priorResponse }.toList().asReversed()
            var id = firstId
            for ((index, hop) in hops.withIndex()) {
                val next = hops.getOrNull(index + 1)?.request ?: response.request
                val endedAt = Instant.fromEpochMilliseconds(hop.receivedResponseAtMillis)
                recorder.recordRequestBody(id, bodySentWith(hop.request))
                recorder.receive(id, hop.code, hop.headers.pairs())
                recorder.finishHop(id, redirectedTo = next.url.toString().takeIf { hop.isRedirect }, endDate = endedAt)
                id = recorder.begin(next.method, next.url.toString(), next.recordedHeaders(), startDate = endedAt)
            }
            return id
        }

        /** Hands the app a body that records itself as it is read; an empty one ends the transaction now. */
        private fun recordBody(id: Uuid, response: Response): Response {
            val body = response.body
            val contentType = body.contentType()?.toString()
            if (!response.hasBody || body.contentLength() == 0L) {
                recorder.finish(id, body = null)
                return response
            }
            val bodyCapture = BodyCapture(recorder.maximumBodySize)
            val capturing = CapturingResponseBody(body, bodyCapture) { end ->
                recorder.finishReading(id, bodyCapture, contentType, body.contentLength(), end, isCancelled)
            }
            return response.newBuilder().body(capturing).build()
        }

        /**
         * A rule's headers as OkHttp takes them. Host data is untrusted: a name OkHttp refuses
         * (a space, a colon) is left out rather than failing the app's call.
         */
        private fun mockHeaders(rule: MockRule): Headers {
            val builder = Headers.Builder()
            for ((name, value) in ResponseMocks.responseHeaders(rule)) {
                try {
                    builder.addUnsafeNonAscii(name, value)
                } catch (_: IllegalArgumentException) {
                    // Left out; the rest of the rule still answers.
                }
            }
            return builder.build()
        }

        /**
         * The app's body, if [hop] carried it. A 307 or 308 sends the body again; a 301, 302
         * or 303 after a POST turns the request into a GET without one, and that GET's row
         * must not show a body that was never sent.
         */
        private fun bodySentWith(hop: Request): HttpBody? = requestBody?.captured.takeIf { hop.body != null }

        private fun recordUnsentBody(id: Uuid) {
            recorder.recordRequestBody(id, requestBody?.captureUnsent())
        }
    }
}

/**
 * The headers as the app set them, plus the two OkHttp derives from the body later on
 * (`Content-Type`, `Content-Length`), which the app thinks of as part of its request.
 */
private fun Request.recordedHeaders(): List<Pair<String, String>> {
    val derived = buildList {
        val body = body ?: return@buildList
        if (header("Content-Type") == null) body.contentType()?.let { add("Content-Type" to it.toString()) }
        if (header("Content-Length") == null && body.contentLength() >= 0) add("Content-Length" to body.contentLength().toString())
    }
    return headers.pairs() + derived
}

/**
 * The headers as pairs of Lantern's own, read by index. Iterating [Headers] would hand over
 * OkHttp's `kotlin.Pair`s, which come from the app's copy of the Kotlin library; the agent
 * (docs/android-no-sdk.md) runs Lantern on a copy of its own, and the two can't be mixed.
 */
private fun Headers.pairs(): List<Pair<String, String>> = List(size) { index -> name(index) to value(index) }

/** Whether a body may follow these headers at all (RFC 9110 §6.4.1); OkHttp's own check is internal. */
private val Response.hasBody: Boolean
    get() = request.method != "HEAD" && code !in 100..199 && code != 204 && code != 304
