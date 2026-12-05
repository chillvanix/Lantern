//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * The templates hosts offer for Android apps (Tests/Fixtures/push/android-templates.json):
 * one for each template the Mac app offers for iOS, each a payload this SDK delivers.
 */
class PushTemplatesTest {
    private val templates: List<JsonObject> =
        Json.parseToJsonElement(File(System.getProperty("lantern.pushTemplates")).readText()).jsonArray.map { it.jsonObject }

    /** The ids of the iOS templates (Apps/Mac/Model/PushStore.swift), so hosts can offer the counterpart. */
    @Test
    fun thereIsATemplateForEachIosOne() {
        val iosTemplates = listOf("alert", "badge", "deeplink", "silent", "actions", "rich", "time-sensitive", "thread")

        assertEquals(iosTemplates, templates.map { it.getValue("id").jsonPrimitive.content })
    }

    @Test
    fun everyTemplateHasATitleAndANote() {
        for (template in templates) {
            assertTrue(template.getValue("title").jsonPrimitive.content.isNotBlank())
            assertTrue(template.getValue("note").jsonPrimitive.content.isNotBlank())
        }
    }

    @Test
    fun everyPayloadIsAnFcmMessageTheSdkAccepts() {
        for (template in templates) {
            PushPayload.parse(template.getValue("payload").toString()) // throws InvalidPushPayload otherwise
        }
    }

    /** Only the data-only template needs Firebase; every other one shows something without it. */
    @Test
    fun onlyTheDataOnlyTemplateHasNothingToShow() {
        val silent = templates.filterNot { PushPayload.parse(it.getValue("payload").toString()).isNotification }

        assertEquals(listOf("silent"), silent.map { it.getValue("id").jsonPrimitive.content })
    }
}
