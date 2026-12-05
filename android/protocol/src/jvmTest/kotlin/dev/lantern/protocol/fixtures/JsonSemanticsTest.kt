//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.fixtures

import kotlin.test.Test
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlinx.serialization.json.Json

/** The comparison every fixture test relies on has to be strict in exactly the right places. */
class JsonSemanticsTest {
    private fun difference(expected: String, actual: String) =
        firstDifference(Json.parseToJsonElement(expected), Json.parseToJsonElement(actual))

    @Test
    fun keyOrderWhitespaceAndEscapedSlashesDoNotMatter() {
        assertNull(difference("""{"a":1,"b":"x/y"}""", """{ "b" : "x\/y", "a" : 1 }"""))
    }

    @Test
    fun anIntegerEqualsTheSameDecimal() {
        assertNull(difference("""{"a":3}""", """{"a":3.0}"""))
        assertNull(difference("0.25", "2.5E-1"))
        assertNull(difference("5e-324", "4.9E-324"))
        assertNotNull(difference("0.1", "0.1000000015"))
    }

    @Test
    fun integersAreComparedExactly() {
        assertNotNull(difference("9007199254740993", "9007199254740992"))
        assertNull(difference("9223372036854775807", "9223372036854775807"))
    }

    @Test
    fun typesAreNeverBlurred() {
        assertNotNull(difference("true", "1"))
        assertNotNull(difference("1", "\"1\""))
        assertNotNull(difference("""{"a":null}""", "{}"))
        assertNotNull(difference("[1,2]", "[2,1]"))
    }
}
