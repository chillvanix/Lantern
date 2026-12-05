//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lantern.android.InstrumentedHost
import dev.lantern.android.Lantern
import dev.lantern.android.addLantern
import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.HttpTransaction
import dev.lantern.protocol.MockRule
import dev.lantern.protocol.NetworkChannel
import dev.lantern.protocol.NetworkDeviceMessage
import dev.lantern.protocol.NetworkHostMessage
import dev.lantern.protocol.PluginId
import java.net.HttpURLConnection
import java.net.URL
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlin.uuid.Uuid
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.io.bytestring.ByteString
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.runner.RunWith

/**
 * The network inspector end to end on Android: the app's OkHttp and the platform's own
 * `HttpURLConnection` (not the JVM's) are recorded through the public API, the transactions
 * reach a host over the SDK's socket, and the host's mock rules answer requests without the
 * network — until the host leaves.
 */
@RunWith(AndroidJUnit4::class)
class NetworkOverSocketTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val server = MockWebServer().apply { start() }
    private val client = OkHttpClient.Builder().addLantern().build()
    private val connection = InstrumentedHost.connect(context)

    @AfterTest
    fun cleanUp() {
        connection.close()
        server.close()
        client.connectionPool.evictAll()
    }

    @Test
    fun theAppOffersResponseMocks() = runBlocking<Unit> {
        val hello = AppChannel.decodeDevice(withTimeout(10_000) { connection.incoming.first { it.plugin == PluginId.App } })

        val info = (hello as AppDeviceMessage.Hello).appInfo
        assertContains(info.plugins, PluginId.Network)
        assertContains(info.capabilities.orEmpty(), AppCapability.RESPONSE_MOCKS)
    }

    @Test
    fun aHostSeesOkHttpCallsWithTheirResponses() = runBlocking<Unit> {
        server.enqueue(MockResponse.Builder().setHeader("Content-Type", "application/json").body("""{"menu":[]}""").build())
        val url = server.url("/menu").toString()

        val code = withContext(Dispatchers.IO) { client.newCall(Request.Builder().url(url).build()).execute().use { it.body.string(); it.code } }

        assertEquals(200, code)
        val transaction = nextEnded(url)
        assertEquals(200, transaction.statusCode)
        assertEquals("""{"menu":[]}""", transaction.responseBody?.data?.toByteArray()?.decodeToString())
    }

    @Test
    fun aHostsMockAnswersOkHttpWithoutTheNetwork() = runBlocking<Unit> {
        val url = server.url("/todos/1").toString()
        val rule = MockRule(Uuid.random(), urlPattern = server.url("/todos/*").toString(), statusCode = 418, body = ByteString("mocked".encodeToByteArray()))
        setMocks(listOf(rule))

        val body = withContext(Dispatchers.IO) { client.newCall(Request.Builder().url(url).build()).execute().use { it.body.string() } }

        assertEquals("mocked", body)
        assertEquals(0, server.requestCount)
        assertEquals(rule.id, nextEnded(url).mockRuleId)
    }

    @Test
    fun androidsHttpURLConnectionIsRecordedAndFollowsRedirectsOutOfSight() = runBlocking<Unit> {
        server.enqueue(MockResponse.Builder().code(302).setHeader("Location", "/b").build())
        server.enqueue(MockResponse.Builder().body("b").build())
        val url = server.url("/a").toString()

        val body = withContext(Dispatchers.IO) { open(url).inputStream.use { it.readBytes().decodeToString() } }

        assertEquals("b", body)
        val transaction = nextEnded(url)
        assertEquals(200, transaction.statusCode)
        assertEquals(server.url("/b").toString(), transaction.responseHeaders.firstOrNull { it.name == NetworkRecorder.FINAL_URL_HEADER }?.value)
    }

    @Test
    fun aHostsMockAnswersHttpURLConnectionWithoutTheNetwork() = runBlocking<Unit> {
        val url = server.url("/profile").toString()
        val rule = MockRule(Uuid.random(), urlPattern = url, headers = listOf(HttpHeader("X-Mocked", "yes")), body = ByteString("me".encodeToByteArray()))
        setMocks(listOf(rule))

        val (header, body) = withContext(Dispatchers.IO) {
            val connection = open(url)
            connection.getHeaderField("X-Mocked") to connection.inputStream.use { it.readBytes().decodeToString() }
        }

        assertEquals("yes", header)
        assertEquals("me", body)
        assertEquals(0, server.requestCount)
        assertEquals(rule.id, nextEnded(url).mockRuleId)
    }

    @Test
    fun disconnectingDuringAMocksDelayCancelsTheRequest() = runBlocking<Unit> {
        val url = server.url("/slow").toString()
        setMocks(listOf(MockRule(Uuid.random(), urlPattern = url, delay = 10.0)))
        val connection = open(url)

        val response = async(Dispatchers.IO) { runCatching { connection.responseCode } }
        delay(300)
        connection.disconnect()

        assertFails { response.await().getOrThrow() }
        val transaction = nextEnded(url)
        assertEquals(HttpTransaction.State.Failed, transaction.state)
        assertEquals(NetworkRecorder.CANCELLED, transaction.errorDescription)
    }

    /** `if (code != 200) return` under ART: the row ends once the collector finds the connection gone. */
    @Test
    fun aStatusTheAppOnlyLooksAtStillEndsItsRow() = runBlocking<Unit> {
        server.enqueue(MockResponse.Builder().code(500).body("unread").build())
        val url = server.url("/unread").toString()

        val code = withContext(Dispatchers.IO) { open(url).responseCode }
        val collecting = launch(Dispatchers.Default) {
            while (isActive) {
                Runtime.getRuntime().gc()
                delay(50)
            }
        }

        try {
            val transaction = nextEnded(url)
            assertEquals(500, code)
            assertEquals(HttpTransaction.State.Completed, transaction.state)
            assertEquals(500, transaction.statusCode)
        } finally {
            collecting.cancel()
        }
    }

    @Test
    fun aHostsMocksLeaveWithIt() = runBlocking<Unit> {
        val url = server.url("/menu").toString()
        setMocks(listOf(MockRule(Uuid.random(), urlPattern = url, body = ByteString("mocked".encodeToByteArray()))))
        server.enqueue(MockResponse.Builder().body("real").build())

        connection.close()
        waitUntil { Lantern.network.mocks.all.isEmpty() }
        val body = withContext(Dispatchers.IO) { client.newCall(Request.Builder().url(url).build()).execute().use { it.body.string() } }

        assertEquals("real", body)
        assertEquals(1, server.requestCount)
    }

    // MARK: - Talking to the SDK

    private fun open(url: String): HttpURLConnection = Lantern.track(URL(url).openConnection() as HttpURLConnection)

    /** Sends the rules, and waits until the app applies them: `setMocks` has no reply. */
    private suspend fun setMocks(rules: List<MockRule>) {
        connection.send(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(rules)))
        waitUntil { Lantern.network.mocks.all.map { it.id } == rules.map { it.id } }
    }

    /** The first transaction for [url] that a host is sent once it has ended. */
    private suspend fun nextEnded(url: String): HttpTransaction = withTimeout(10_000) {
        var found: HttpTransaction? = null
        connection.incoming.first { envelope ->
            if (envelope.plugin != PluginId.Network) return@first false
            val transactions = when (val message = NetworkChannel.decodeDevice(envelope)) {
                is NetworkDeviceMessage.History -> message.transactions
                is NetworkDeviceMessage.Update -> message.transactions
                NetworkDeviceMessage.Cleared -> emptyList()
            }
            found = transactions.lastOrNull { it.url == url && it.state != HttpTransaction.State.Pending }
            found != null
        }
        checkNotNull(found)
    }

    private suspend fun waitUntil(condition: () -> Boolean) = withTimeout(10_000) {
        while (!condition()) delay(10)
    }
}
