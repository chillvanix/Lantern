//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import dev.lantern.android.Lantern
import dev.lantern.android.addLantern
import io.ktor.client.HttpClient
import io.ktor.client.engine.okhttp.OkHttp
import io.ktor.client.request.get
import io.ktor.client.statement.bodyAsBytes
import java.net.HttpURLConnection
import java.net.URL
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * The HTTP stacks Lantern records on Android, each fetching a todo of its own so that they
 * are easy to tell apart in the host: the twin of the iOS demo's `NetworkStack`.
 */
enum class HttpStack(val title: String) {
    OkHttp("OkHttp"),
    UrlConnection("HttpURLConnection"),
    Ktor("Ktor (OkHttp engine)"),
    ;

    val url: String get() = "https://jsonplaceholder.typicode.com/todos/${ordinal + 1}"
}

/** Public, key-less endpoints so the demo works out of the box — the same ones the iOS demo calls. */
class DemoApi {
    /** One line of setup per client: that is all Lantern needs. */
    private val okHttp = OkHttpClient.Builder().addLantern().build()
    private val ktor = HttpClient(OkHttp) { engine { config { addLantern() } } }

    suspend fun menu(): String = get("https://dummyjson.com/recipes?limit=5&select=name,cuisine,rating").describe()

    suspend fun menuJson(): ByteArray = get("https://dummyjson.com/recipes?limit=5&select=name,cuisine,rating").body

    suspend fun placeOrder(milk: String): String =
        request("https://jsonplaceholder.typicode.com/posts", method = "POST", body = """{"drink":"Flat White","milk":"$milk"}""").describe()

    suspend fun status(code: Int): String = get("https://httpbin.org/status/$code").describe()

    /** Eight requests at once, as a screen that loads its sections in parallel would. */
    suspend fun burst(): String = coroutineScope {
        val responses = (1..8).map { id -> async { get("https://jsonplaceholder.typicode.com/todos/$id") } }.awaitAll()
        "${responses.count { it.code == 200 }} of 8 succeeded"
    }

    /** The same kind of request through [stack]; mock its URL from the host to see that stack answered. */
    suspend fun todo(stack: HttpStack): String {
        val response = when (stack) {
            HttpStack.OkHttp -> withContext(Dispatchers.IO) {
                okHttp.newCall(Request.Builder().url(stack.url).build()).execute().use { Response(it.code, it.body.bytes()) }
            }
            HttpStack.UrlConnection -> get(stack.url)
            HttpStack.Ktor -> ktor.get(stack.url).let { Response(it.status.value, it.bodyAsBytes()) }
        }
        return "${stack.title}: ${response.describe()}"
    }

    private suspend fun get(url: String): Response = request(url, method = "GET", body = null)

    private suspend fun request(url: String, method: String, body: String?): Response = withContext(Dispatchers.IO) {
        val connection = Lantern.track(URL(url).openConnection() as HttpURLConnection)
        try {
            connection.requestMethod = method
            connection.setRequestProperty("Accept", "application/json")
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.outputStream.use { it.write(body.toByteArray()) }
            }
            val code = connection.responseCode
            val stream = if (code >= 400) connection.errorStream else connection.inputStream
            Response(code, stream?.use { it.readBytes() } ?: ByteArray(0))
        } finally {
            connection.disconnect()
        }
    }

    class Response(val code: Int, val body: ByteArray) {
        fun describe(): String = "HTTP $code · ${body.size} bytes"
    }
}
