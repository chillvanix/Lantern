//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.android.network.okhttp.LanternInterceptor
import dev.lantern.android.network.urlconnection.RecordedHttpURLConnection
import io.ktor.client.HttpClient
import io.ktor.client.engine.okhttp.OkHttp
import io.ktor.client.request.header
import io.ktor.client.request.request
import io.ktor.client.request.setBody
import io.ktor.client.statement.bodyAsBytes
import io.ktor.http.ContentType
import io.ktor.http.HttpMethod
import io.ktor.http.content.ByteArrayContent
import java.net.HttpURLConnection
import java.net.URI
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.future.asCompletableFuture
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** OkHttp with Lantern's interceptor, as `addLantern()` installs it. */
internal class OkHttpStack(capture: NetworkCapture, configure: OkHttpClient.Builder.() -> Unit = {}) : HttpStack {
    val client: OkHttpClient = OkHttpClient.Builder().apply(configure).addInterceptor(LanternInterceptor(capture)).build()
    private val threads = Executors.newCachedThreadPool()

    override fun start(request: TestRequest): InFlight {
        val call = client.newCall(
            Request.Builder()
                .url(request.url)
                .apply { request.headers.forEach { (name, value) -> addHeader(name, value) } }
                .method(request.method, request.body?.toRequestBody(request.contentType.toMediaType()))
                .build(),
        )
        val response = CompletableFuture.supplyAsync({
            call.execute().use { response ->
                TestResponse(response.code, response.headers.associate { (name, value) -> name.lowercase() to value }, response.body.bytes())
            }
        }, threads)
        return InFlight(response) { call.cancel() }
    }

    override fun close() {
        threads.shutdownNow()
        client.dispatcher.executorService.shutdown()
        client.connectionPool.evictAll()
    }
}

/** `HttpURLConnection` wrapped by `Lantern.track`, used the way most apps use it. */
internal class UrlConnectionStack(private val capture: NetworkCapture) : HttpStack {
    private val threads = Executors.newCachedThreadPool()

    override fun start(request: TestRequest): InFlight {
        val connection = RecordedHttpURLConnection(URI(request.url).toURL().openConnection() as HttpURLConnection, capture)
        val response = CompletableFuture.supplyAsync({
            connection.requestMethod = request.method
            request.headers.forEach { (name, value) -> connection.addRequestProperty(name, value) }
            if (request.body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", request.contentType)
                connection.outputStream.use { it.write(request.body) }
            }
            val code = connection.responseCode
            val stream = if (code >= HttpURLConnection.HTTP_BAD_REQUEST) connection.errorStream else connection.inputStream
            val body = stream?.use { it.readBytes() } ?: ByteArray(0)
            val headers = connection.headerFields.entries
                .filter { it.key != null }
                .associate { (name, values) -> name!!.lowercase() to values.last() }
            TestResponse(code, headers, body)
        }, threads)
        return InFlight(response) { connection.disconnect() }
    }

    override fun close() {
        threads.shutdownNow()
    }
}

/** Ktor on its OkHttp engine, with Lantern added through the engine's configuration. */
internal class KtorStack(capture: NetworkCapture) : HttpStack {
    private val client = HttpClient(OkHttp) { engine { addInterceptor(LanternInterceptor(capture)) } }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun start(request: TestRequest): InFlight {
        val response = scope.async {
            val response = client.request(request.url) {
                method = HttpMethod.parse(request.method)
                request.headers.forEach { (name, value) -> header(name, value) }
                request.body?.let { setBody(ByteArrayContent(it, ContentType.parse(request.contentType))) }
            }
            val headers = response.headers.entries().associate { (name, values) -> name.lowercase() to values.last() }
            TestResponse(response.status.value, headers, response.bodyAsBytes())
        }
        return InFlight(response.asCompletableFuture()) { response.cancel() }
    }

    override fun close() {
        scope.cancel()
        client.close()
    }
}
