//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import dev.lantern.protocol.PlistValue
import kotlinx.io.bytestring.ByteString

/**
 * The one mapping between Android's preference types and [PlistValue] kinds
 * (docs/protocol.md §10.2), shared by `SharedPreferences` and DataStore so the two can't drift:
 *
 * | Android | kind |
 * |---|---|
 * | `String` | `string` |
 * | `Int` | `integer` |
 * | `Long` | `long` |
 * | `Float` | `float` |
 * | `Double` | `double` (DataStore only) |
 * | `Boolean` | `bool` |
 * | `Set<String>` | `stringSet`, sorted |
 * | `ByteArray` | `data` (DataStore only) |
 */
internal object PreferenceValues {
    /** The typed value of a stored preference, or `null` for a type no Android store produces. */
    fun toPlistValue(value: Any?): PlistValue? = when (value) {
        is String -> PlistValue.String(value)
        is Int -> PlistValue.Integer(value.toLong())
        is Long -> PlistValue.Long(value)
        is Float -> PlistValue.Float(value)
        is Double -> PlistValue.Double(value)
        is Boolean -> PlistValue.Bool(value)
        is Set<*> -> PlistValue.StringSet.of(value.filterIsInstance<String>().toSet())
        is ByteArray -> PlistValue.Data(ByteString(value))
        else -> null
    }

    /**
     * An `integer` as Android's 32-bit `Int`. The wire allows 64 bits (Apple's `Int`), so a
     * host can send a value that doesn't fit; it is refused rather than silently wrapped.
     */
    fun int32(value: PlistValue.Integer): Int {
        if (value.value !in Int.MIN_VALUE..Int.MAX_VALUE) {
            throw PreferenceWriteException(
                "${value.value} doesn't fit in an integer (32 bits); choose the long type for larger numbers.",
            )
        }
        return value.value.toInt()
    }

    /** The refusal for a kind that [storeName] has no type for. */
    fun unsupported(kind: PlistValue.Kind, storeName: String): PreferenceWriteException =
        PreferenceWriteException("$storeName can't store a ${kind.wireName} value.")
}
