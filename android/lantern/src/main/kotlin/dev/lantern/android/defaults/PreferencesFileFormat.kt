//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import java.io.IOException

/**
 * Reads a DataStore Preferences file (`*.preferences_pb`) without DataStore.
 *
 * The file is one protocol buffer, defined by DataStore's `preferences.proto`:
 *
 * ```proto
 * message PreferenceMap { map<string, Value> preferences = 1; }
 * message Value {
 *   oneof ValueCase {
 *     bool boolean = 1;  float float = 2;  int32 integer = 3;  int64 long = 4;
 *     string string = 5; StringSet string_set = 6; double double = 7; bytes bytes = 8;
 *   }
 * }
 * message StringSet { repeated string strings = 1; }
 * ```
 *
 * Why not DataStore's own serializer: its Kotlin API has changed shape between releases
 * (`Serializer` over streams in 1.0, an okio serializer since 1.1), and the SDK must work
 * with whichever DataStore an app ships, or none. The file format can't change that way —
 * apps' existing files must keep loading — so it is the steadier contract. The SDK's tests
 * hold this reader to files written by the real DataStore.
 */
internal object PreferencesFileFormat {
    /**
     * Every preference in [bytes], typed the way DataStore returns it (`Int`, `Long`, `Float`,
     * `Double`, `Boolean`, `String`, `Set<String>`, `ByteArray`). A value of a type this
     * reader doesn't know yet is skipped.
     *
     * @throws IOException when [bytes] isn't a well-formed preferences file.
     */
    fun decode(bytes: ByteArray): Map<String, Any> {
        val preferences = LinkedHashMap<String, Any>()
        ProtoReader(bytes).forEachField { field, reader ->
            if (field == PREFERENCES_FIELD) {
                readEntry(reader.lengthDelimited())?.let { (key, value) -> preferences[key] = value }
            } else {
                reader.skip()
            }
        }
        return preferences
    }

    private fun readEntry(entry: ProtoReader): Pair<String, Any>? {
        var key = ""
        var value: Any? = null
        entry.forEachField { field, reader ->
            when (field) {
                ENTRY_KEY_FIELD -> key = reader.string()
                ENTRY_VALUE_FIELD -> value = readValue(reader.lengthDelimited())
                else -> reader.skip()
            }
        }
        return value?.let { key to it }
    }

    private fun readValue(message: ProtoReader): Any? {
        var value: Any? = null
        message.forEachField { field, reader ->
            when (field) {
                VALUE_BOOLEAN -> value = reader.varint() != 0L
                VALUE_FLOAT -> value = Float.fromBits(reader.fixed32())
                // int32 is written sign-extended to 64 bits; the low 32 are the value.
                VALUE_INTEGER -> value = reader.varint().toInt()
                VALUE_LONG -> value = reader.varint()
                VALUE_STRING -> value = reader.string()
                VALUE_STRING_SET -> value = readStringSet(reader.lengthDelimited())
                VALUE_DOUBLE -> value = Double.fromBits(reader.fixed64())
                VALUE_BYTES -> value = reader.bytes()
                else -> reader.skip()
            }
        }
        return value
    }

    private fun readStringSet(message: ProtoReader): Set<String> {
        val strings = LinkedHashSet<String>()
        message.forEachField { field, reader ->
            if (field == STRING_SET_STRINGS) strings += reader.string() else reader.skip()
        }
        return strings
    }

    private const val PREFERENCES_FIELD = 1
    private const val ENTRY_KEY_FIELD = 1
    private const val ENTRY_VALUE_FIELD = 2
    private const val VALUE_BOOLEAN = 1
    private const val VALUE_FLOAT = 2
    private const val VALUE_INTEGER = 3
    private const val VALUE_LONG = 4
    private const val VALUE_STRING = 5
    private const val VALUE_STRING_SET = 6
    private const val VALUE_DOUBLE = 7
    private const val VALUE_BYTES = 8
    private const val STRING_SET_STRINGS = 1
}

/**
 * Just enough of the protocol buffers wire format to read the messages above: varints,
 * fixed 32/64-bit values and length-delimited fields, each checked against the bounds and
 * against the wire type the field was written with.
 */
private class ProtoReader(private val bytes: ByteArray, private var position: Int = 0, private val end: Int = bytes.size) {
    /** The wire type of the field being read. */
    private var wireType = VARINT

    /** Calls [read] for every field; [read] must consume the field's value through the reader. */
    fun forEachField(read: (field: Int, reader: ProtoReader) -> Unit) {
        while (position < end) {
            val tag = rawVarint()
            wireType = (tag and 0x7).toInt()
            val field = (tag ushr 3).toInt()
            if (field == 0) throw IOException("A preferences file holds a field numbered 0")
            read(field, this)
        }
    }

    fun varint(): Long {
        expect(VARINT)
        return rawVarint()
    }

    fun fixed32(): Int {
        expect(FIXED32)
        return rawLittleEndian(byteCount = 4).toInt()
    }

    fun fixed64(): Long {
        expect(FIXED64)
        return rawLittleEndian(byteCount = 8)
    }

    fun bytes(): ByteArray {
        val range = lengthDelimitedRange()
        return bytes.copyOfRange(range.first, range.last + 1)
    }

    fun string(): String {
        val range = lengthDelimitedRange()
        return String(bytes, range.first, range.count(), Charsets.UTF_8)
    }

    /** A nested message, read by its own reader over the same bytes. */
    fun lengthDelimited(): ProtoReader {
        val range = lengthDelimitedRange()
        return ProtoReader(bytes, range.first, range.last + 1)
    }

    /** Moves past the current field's value, whatever its wire type. */
    fun skip() {
        when (wireType) {
            VARINT -> rawVarint()
            FIXED64 -> rawLittleEndian(byteCount = 8)
            LENGTH_DELIMITED -> lengthDelimitedRange()
            FIXED32 -> rawLittleEndian(byteCount = 4)
            else -> throw IOException("A preferences file uses the unsupported wire type $wireType")
        }
    }

    /** Reads a length, moves past that many bytes, and returns where they were. */
    private fun lengthDelimitedRange(): IntRange {
        expect(LENGTH_DELIMITED)
        val length = rawVarint()
        if (length < 0 || length > end - position) throw IOException("A field in a preferences file runs past its end")
        val start = position
        position += length.toInt()
        return start until position
    }

    private fun rawVarint(): Long {
        var result = 0L
        var shift = 0
        while (shift < 64) {
            val byte = nextByte()
            result = result or ((byte and 0x7F).toLong() shl shift)
            if (byte and 0x80 == 0) return result
            shift += 7
        }
        throw IOException("A varint in a preferences file is longer than 10 bytes")
    }

    private fun rawLittleEndian(byteCount: Int): Long {
        var result = 0L
        for (index in 0 until byteCount) result = result or (nextByte().toLong() shl (8 * index))
        return result
    }

    private fun expect(type: Int) {
        if (wireType != type) throw IOException("A preferences file has wire type $wireType where $type belongs")
    }

    private fun nextByte(): Int {
        if (position >= end) throw IOException("A preferences file ends in the middle of a value")
        return bytes[position++].toInt() and 0xFF
    }

    private companion object {
        const val VARINT = 0
        const val FIXED64 = 1
        const val LENGTH_DELIMITED = 2
        const val FIXED32 = 5
    }
}
