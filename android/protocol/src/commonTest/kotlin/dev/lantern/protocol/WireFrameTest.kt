//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlinx.io.bytestring.ByteString
import kotlinx.io.bytestring.encodeToByteString

class WireFrameTest {
    @Test
    fun aFrameRoundTrips() {
        val envelope = Envelope(PluginId.Logs, """{"clear":{}}""".encodeToByteString())
        val frame = WireFrame.encode(envelope)

        val length = WireFrame.payloadLength(frame.copyOfRange(0, WireFrame.HEADER_SIZE))
        assertEquals(frame.size - WireFrame.HEADER_SIZE, length)
        assertEquals(envelope, WireFrame.decode(frame.copyOfRange(WireFrame.HEADER_SIZE, frame.size)))
    }

    @Test
    fun theHeaderIsABigEndianPayloadLength() {
        val frame = WireFrame.encode(Envelope(PluginId("ab"), ByteString(ByteArray(300))))
        // 1 (id length) + 2 (id) + 300 (body) = 303 = 0x012F.
        assertContentEquals(byteArrayOf(0, 0, 0x01, 0x2F, 2, 'a'.code.toByte(), 'b'.code.toByte()), frame.copyOfRange(0, 7))
    }

    @Test
    fun aLengthAboveTheReceiversLimitIsRefused() {
        val header = byteArrayOf(0, 0x10, 0, 0x01) // 1 MiB + 1
        assertEquals(WireFrame.MAXIMUM_HOST_MESSAGE_LENGTH + 1, WireFrame.payloadLength(header))
        val error = assertFailsWith<FrameException.TooLarge> { WireFrame.payloadLength(header, WireFrame.MAXIMUM_HOST_MESSAGE_LENGTH) }
        assertEquals(WireFrame.MAXIMUM_HOST_MESSAGE_LENGTH + 1L, error.length)
    }

    @Test
    fun aLengthAboveTwoGibibytesIsTooLargeNotNegative() {
        assertFailsWith<FrameException.TooLarge> { WireFrame.payloadLength(byteArrayOf(-1, -1, -1, -1)) }
    }

    @Test
    fun aPluginIdLongerThan255BytesIsTruncated() {
        val frame = WireFrame.encode(Envelope(PluginId("x".repeat(300)), ByteString()))
        assertEquals(255, frame[WireFrame.HEADER_SIZE].toInt() and 0xFF)
        assertEquals(WireFrame.HEADER_SIZE + 1 + 255, frame.size)
    }

    @Test
    fun anEmptyPayloadIsMalformed() {
        assertFailsWith<FrameException.Malformed> { WireFrame.decode(ByteArray(0)) }
        assertFailsWith<FrameException.Malformed> { WireFrame.payloadLength(ByteArray(3)) }
    }
}
