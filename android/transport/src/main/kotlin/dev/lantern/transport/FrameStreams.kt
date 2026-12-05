//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.transport

import dev.lantern.protocol.Envelope
import dev.lantern.protocol.FrameException
import dev.lantern.protocol.WireFrame
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream

/**
 * Reads frames from a blocking stream, one at a time.
 *
 * The length is checked against [maximumLength] before the payload is allocated, so a
 * peer announcing a 4 GiB frame costs four bytes of reading, not four gigabytes of memory.
 */
public class FrameReader(input: InputStream, private val maximumLength: Int = WireFrame.MAXIMUM_LENGTH) {
    private val input = DataInputStream(input.buffered())

    /**
     * The next envelope, or `null` when the peer closed the stream between two frames.
     *
     * @throws FrameException for a frame the receiver must refuse.
     * @throws EOFException when the stream ends inside a frame.
     * @throws java.io.IOException when the stream fails.
     */
    public fun read(): Envelope? {
        val header = ByteArray(WireFrame.HEADER_SIZE)
        val first = input.read()
        if (first == -1) return null
        header[0] = first.toByte()
        input.readFully(header, 1, WireFrame.HEADER_SIZE - 1)
        val payload = ByteArray(WireFrame.payloadLength(header, maximumLength))
        input.readFully(payload)
        return WireFrame.decode(payload)
    }
}

/** Writes frames to a blocking stream. Not thread-safe: [WireConnection] serializes its writes. */
public class FrameWriter(output: OutputStream, private val maximumLength: Int = WireFrame.MAXIMUM_LENGTH) {
    private val output = BufferedOutputStream(output)

    /**
     * Writes and flushes one frame.
     *
     * @throws FrameException.TooLarge for a frame the peer is guaranteed to refuse: sending it
     *   would only make the peer drop the connection, so it is reported here instead.
     */
    public fun write(envelope: Envelope) {
        val frame = WireFrame.encode(envelope)
        val payloadLength = frame.size - WireFrame.HEADER_SIZE
        if (payloadLength > maximumLength) throw FrameException.TooLarge(payloadLength.toLong(), maximumLength)
        output.write(frame)
        output.flush()
    }
}
