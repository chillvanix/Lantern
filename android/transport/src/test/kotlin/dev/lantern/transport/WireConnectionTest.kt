//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.transport

import dev.lantern.protocol.Envelope
import dev.lantern.protocol.FrameException
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.WireFrame
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.io.bytestring.ByteString
import kotlinx.io.bytestring.encodeToByteString

class WireConnectionTest {
    private val server = ServerSocket(0, 1, InetAddress.getLoopbackAddress())

    @AfterTest
    fun closeServer() = server.close()

    /** A real loopback TCP pair: the client as a [WireConnection], the server end as raw streams. */
    private fun connect(maximumInboundLength: Int = WireFrame.MAXIMUM_LENGTH): Pair<WireConnection, java.net.Socket> {
        val client = WireConnection(TcpWireSocket.connect("127.0.0.1", server.localPort), maximumInboundLength)
        return client to server.accept()
    }

    private fun envelope(index: Int) = Envelope(PluginId.Logs, """{"n":$index}""".encodeToByteString())

    @Test
    fun framesArriveInOrderAndTheFlowEndsWhenThePeerCloses() = runBlocking {
        val (connection, peer) = connect()
        peer.getOutputStream().use { output ->
            repeat(3) { output.write(WireFrame.encode(envelope(it))) }
        }
        val received = withTimeout(5_000) { connection.incoming.toList() }
        assertEquals(List(3, ::envelope), received)
        connection.close()
    }

    @Test
    fun concurrentSendsNeverInterleave() = runBlocking {
        val (connection, peer) = connect()
        val big = ByteString(ByteArray(64 * 1024) { 'x'.code.toByte() })
        // The peer reads while the frames are written: 3 MiB don't fit in the socket's buffers.
        val reader = FrameReader(peer.getInputStream())
        val received = async(Dispatchers.IO) { generateSequence { reader.read() }.toList() }

        List(50) { index -> async(Dispatchers.Default) { connection.send(Envelope(PluginId("p$index"), big)) } }.awaitAll()
        connection.close()

        val frames = withTimeout(10_000) { received.await() }
        assertTrue(frames.all { it.body == big })
        assertEquals(List(50) { "p$it" }.toSet(), frames.map { it.plugin.rawValue }.toSet())
    }

    @Test
    fun aFrameOverTheInboundLimitEndsTheFlowWithAnError() = runBlocking {
        val (connection, peer) = connect(maximumInboundLength = 16)
        peer.getOutputStream().write(WireFrame.encode(Envelope(PluginId.App, ByteString(ByteArray(100)))))
        assertFailsWith<FrameException.TooLarge> { withTimeout(5_000) { connection.incoming.toList() } }
        connection.close()
    }

    @Test
    fun aFrameOverTheOutboundLimitIsNeverSent() = runBlocking {
        val output = ByteArrayOutputStream()
        val connection = WireConnection(StreamSocket(ByteArrayInputStream(ByteArray(0)), output), maximumOutboundLength = 16)
        assertFailsWith<FrameException.TooLarge> { connection.send(Envelope(PluginId.App, ByteString(ByteArray(100)))) }
        assertEquals(0, output.size())
    }

    @Test
    fun closingEndsARead() = runBlocking {
        val (connection, _) = connect()
        val reading = async { runCatching { connection.incoming.take(1).toList() } }
        connection.close()
        withTimeout(5_000) { reading.await() }
        assertTrue(!connection.isOpen)
    }

    @Test
    fun aStreamEndingInsideAFrameIsAnError() {
        val truncated = WireFrame.encode(envelope(1)).copyOfRange(0, 7)
        assertFailsWith<EOFException> { FrameReader(ByteArrayInputStream(truncated)).read() }
        assertNull(FrameReader(ByteArrayInputStream(ByteArray(0))).read())
    }

    private class StreamSocket(override val input: InputStream, override val output: OutputStream) : WireSocket {
        override fun close() = Unit
    }
}
