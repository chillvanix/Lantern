//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.transport

import dev.lantern.protocol.Envelope
import dev.lantern.protocol.WireFrame
import java.io.Closeable
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * A byte stream to a peer: a TCP socket in a desktop host, a `LocalSocket` in the Android
 * SDK. The seam that keeps [WireConnection] free of either platform.
 */
public interface WireSocket : Closeable {
    public val input: InputStream
    public val output: OutputStream
}

/**
 * One framed, bidirectional connection between an app and a host.
 *
 * Reading and writing are independent: one coroutine collects [incoming] while any number
 * of others [send]. Blocking stream I/O runs on [Dispatchers.IO], never on the caller's
 * thread.
 *
 * @param maximumInboundLength frames above this close the connection. An app passes
 *   [WireFrame.MAXIMUM_HOST_MESSAGE_LENGTH]: hosts only ever send small commands.
 * @param maximumOutboundLength frames above this are refused before they are sent: the
 *   peer would only drop the connection over them. A host passes
 *   [WireFrame.MAXIMUM_HOST_MESSAGE_LENGTH].
 */
public class WireConnection(
    private val socket: WireSocket,
    maximumInboundLength: Int = WireFrame.MAXIMUM_LENGTH,
    maximumOutboundLength: Int = WireFrame.MAXIMUM_LENGTH,
) : Closeable {
    private val reader = FrameReader(socket.input, maximumInboundLength)
    private val writer = FrameWriter(socket.output, maximumOutboundLength)
    private val writeLock = Mutex()
    private val isClosed = AtomicBoolean(false)

    /**
     * The peer's frames, in order. Collect it from one coroutine at a time; a collection
     * that stops early (`first { … }` during a handshake) leaves the following frames for
     * the next one.
     *
     * The next frame is read only after the collector has handled the previous one, so a
     * slow consumer slows the peer down (through the socket's own buffers) instead of
     * piling frames up in memory. The flow completes when the peer closes the stream
     * between two frames, and throws [dev.lantern.protocol.FrameException] for a frame
     * that must be refused or [java.io.IOException] when the stream breaks.
     *
     * A blocking read can't be cancelled; [close] is what ends it.
     */
    public val incoming: Flow<Envelope> = flow {
        while (true) {
            val envelope = withContext(Dispatchers.IO) { reader.read() } ?: break
            emit(envelope)
        }
    }

    /**
     * Writes one frame. Concurrent calls are serialized, so frames never interleave, and
     * frames sent from one coroutine arrive in the order sent.
     *
     * @throws dev.lantern.protocol.FrameException.TooLarge for a frame over the outbound limit.
     * @throws java.io.IOException when the connection is closed or broken.
     */
    public suspend fun send(envelope: Envelope) {
        writeLock.withLock {
            withContext(Dispatchers.IO) { writer.write(envelope) }
        }
    }

    public val isOpen: Boolean get() = !isClosed.get()

    /** Closes the socket, which also ends a read in progress. Safe to call more than once. */
    override fun close() {
        if (isClosed.compareAndSet(false, true)) socket.close()
    }
}
