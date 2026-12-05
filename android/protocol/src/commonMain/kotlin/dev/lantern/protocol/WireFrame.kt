//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import kotlinx.io.bytestring.ByteString
import kotlinx.io.bytestring.encodeToByteString

/**
 * Length-prefixed frames, the same in both directions (docs/protocol.md §3):
 *
 * ```
 * ┌───────────────────┬─────────────┬──────────────────┬──────────────────────┐
 * │ length            │ id length   │ plugin id        │ body                 │
 * │ UInt32 big-endian │ UInt8 (n)   │ n bytes, UTF-8   │ length − 1 − n bytes │
 * └───────────────────┴─────────────┴──────────────────┴──────────────────────┘
 * ```
 *
 * Reading is split in two steps, [payloadLength] and [decode], so that a reader can check
 * the length before it allocates anything for the payload.
 */
public object WireFrame {
    public const val HEADER_SIZE: Int = 4

    /** Frames above this close the connection, in either direction. */
    public const val MAXIMUM_LENGTH: Int = 64 * 1024 * 1024

    /** Hosts only send small commands; an app refuses anything bigger from them. */
    public const val MAXIMUM_HOST_MESSAGE_LENGTH: Int = 1024 * 1024

    /** Longer plugin ids are truncated by the sender; the id length is one byte. */
    public const val MAXIMUM_PLUGIN_ID_LENGTH: Int = 255

    /** The complete frame: header, plugin id and body. */
    public fun encode(envelope: Envelope): ByteArray {
        val id = envelope.plugin.rawValue.encodeToByteString().let { it.substring(0, minOf(it.size, MAXIMUM_PLUGIN_ID_LENGTH)) }
        val payloadLength = 1 + id.size + envelope.body.size
        val frame = ByteArray(HEADER_SIZE + payloadLength)
        frame[0] = (payloadLength ushr 24).toByte()
        frame[1] = (payloadLength ushr 16).toByte()
        frame[2] = (payloadLength ushr 8).toByte()
        frame[3] = payloadLength.toByte()
        frame[HEADER_SIZE] = id.size.toByte()
        id.copyInto(frame, destinationOffset = HEADER_SIZE + 1)
        envelope.body.copyInto(frame, destinationOffset = HEADER_SIZE + 1 + id.size)
        return frame
    }

    /**
     * The payload length a 4-byte [header] announces.
     *
     * @param maximum the receiver's limit: [MAXIMUM_LENGTH], or [MAXIMUM_HOST_MESSAGE_LENGTH]
     *   for an app reading a host's frames.
     * @throws FrameException.Malformed for a zero length.
     * @throws FrameException.TooLarge above [maximum].
     */
    public fun payloadLength(header: ByteArray, maximum: Int = MAXIMUM_LENGTH): Int {
        if (header.size != HEADER_SIZE) throw FrameException.Malformed("A frame header has $HEADER_SIZE bytes, not ${header.size}")
        // Read as a Long: a UInt32 above Int.MAX_VALUE must be "too large", not negative.
        val length = header.fold(0L) { value, byte -> (value shl 8) or (byte.toLong() and 0xFF) }
        if (length == 0L) throw FrameException.Malformed("A frame can't be empty")
        if (length > maximum) throw FrameException.TooLarge(length, maximum)
        return length.toInt()
    }

    /**
     * The envelope in a payload of the length [payloadLength] returned.
     *
     * @throws FrameException.Malformed when the plugin id overruns the payload or isn't UTF-8.
     */
    public fun decode(payload: ByteArray): Envelope {
        if (payload.isEmpty()) throw FrameException.Malformed("A frame can't be empty")
        val idLength = payload[0].toInt() and 0xFF
        if (1 + idLength > payload.size) {
            throw FrameException.Malformed("The plugin id ($idLength bytes) runs past the payload (${payload.size} bytes)")
        }
        val id = try {
            payload.decodeToString(startIndex = 1, endIndex = 1 + idLength, throwOnInvalidSequence = true)
        } catch (_: CharacterCodingException) {
            throw FrameException.Malformed("The plugin id is not valid UTF-8")
        }
        return Envelope(PluginId(id), ByteString(payload, startIndex = 1 + idLength))
    }
}

/** A frame the receiver must refuse — and then close the connection, because the stream can't be trusted past it. */
public sealed class FrameException(message: String) : Exception(message) {
    public class Malformed(reason: String) : FrameException(reason)

    public class TooLarge(public val length: Long, public val maximum: Int) :
        FrameException("A frame of $length bytes is over the limit of $maximum")
}
