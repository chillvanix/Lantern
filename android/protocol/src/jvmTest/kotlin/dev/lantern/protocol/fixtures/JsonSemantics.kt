//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.fixtures

import java.math.BigInteger
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * "Semantically equal", as the fixtures define it (docs/protocol.md §13): key order and
 * whitespace don't matter, and neither does `\/` (the parser has already undone it); but
 * `true` is not `1`, a string is not a number, `null` is not a missing key, and integers
 * are compared exactly — never through a `Double` — while `3` equals `3.0`.
 *
 * @return where [actual] first differs from [expected], or `null` when they are equal.
 */
internal fun firstDifference(expected: JsonElement, actual: JsonElement, path: String = "$"): String? = when {
    expected is JsonObject && actual is JsonObject -> objectDifference(expected, actual, path)
    expected is JsonArray && actual is JsonArray -> arrayDifference(expected, actual, path)
    expected is JsonNull || actual is JsonNull -> if (expected == actual) null else "$path: expected $expected, found $actual"
    expected is JsonPrimitive && actual is JsonPrimitive -> primitiveDifference(expected, actual, path)
    else -> "$path: expected $expected, found $actual"
}

private fun objectDifference(expected: JsonObject, actual: JsonObject, path: String): String? {
    if (expected.keys != actual.keys) {
        return "$path: missing keys ${expected.keys - actual.keys}, unexpected keys ${actual.keys - expected.keys}"
    }
    return expected.keys.sorted().firstNotNullOfOrNull { key -> firstDifference(expected.getValue(key), actual.getValue(key), "$path.$key") }
}

private fun arrayDifference(expected: JsonArray, actual: JsonArray, path: String): String? {
    if (expected.size != actual.size) return "$path: expected ${expected.size} elements, found ${actual.size}"
    return expected.indices.firstNotNullOfOrNull { index -> firstDifference(expected[index], actual[index], "$path[$index]") }
}

private fun primitiveDifference(expected: JsonPrimitive, actual: JsonPrimitive, path: String): String? {
    val expectedKind = expected.kind
    val actualKind = actual.kind
    val equal = expectedKind == actualKind && when (expectedKind) {
        PrimitiveKind.String, PrimitiveKind.Boolean -> expected.content == actual.content
        PrimitiveKind.Number -> numbersEqual(expected.content, actual.content)
    }
    return if (equal) null else "$path: expected $expected ($expectedKind), found $actual ($actualKind)"
}

/**
 * Two integers are compared exactly; otherwise as the `Double`s they denote, since writers
 * differ in how they print one (`5e-324` and `4.9E-324` are the same smallest `Double`).
 */
private fun numbersEqual(expected: String, actual: String): Boolean =
    if (expected.isInteger() && actual.isInteger()) {
        BigInteger(expected) == BigInteger(actual)
    } else {
        expected.toDouble() == actual.toDouble()
    }

private fun String.isInteger(): Boolean = none { it == '.' || it == 'e' || it == 'E' }

private enum class PrimitiveKind { String, Boolean, Number }

private val JsonPrimitive.kind: PrimitiveKind
    get() = when {
        isString -> PrimitiveKind.String
        content == "true" || content == "false" -> PrimitiveKind.Boolean
        else -> PrimitiveKind.Number
    }
