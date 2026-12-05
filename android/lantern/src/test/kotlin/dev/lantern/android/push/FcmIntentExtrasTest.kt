//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.time.Instant

/** A payload in the form Firebase Messaging reads from Play services' intent. */
class FcmIntentExtrasTest {
    private val sentAt = Instant.fromEpochMilliseconds(1_764_000_000_123)

    @Test
    fun aDataMessageCarriesItsDataAndTheDeliveryFields() {
        val extras = extrasOf("""{"data":{"sync":"orders"},"android":{"priority":"high","collapse_key":"sync","ttl":"60s"}}""")

        assertEquals(
            mapOf(
                "sync" to "orders",
                "from" to "lantern",
                "google.message_id" to "lantern:1",
                "google.sent_time" to "1764000000123",
                "google.original_priority" to "high",
                "google.delivered_priority" to "high",
                "collapse_key" to "sync",
                "google.ttl" to "60",
            ),
            extras,
        )
    }

    /** `gcm.n.e` is what makes Firebase treat it as a notification message (`NotificationParams.isNotification`). */
    @Test
    fun aNotificationMessageIsMarkedAndCarriesItsFields() {
        val extras = extrasOf(
            """
            {"notification":{"title":"Ready","body":"Flat White","image":"https://brew.test/a.png"},
             "android":{"notification":{"channel_id":"orders","tag":"o-51","click_action":"OPEN","notification_count":2,
                                        "notification_priority":"PRIORITY_MAX"}}}
            """,
        )

        assertEquals("1", extras["gcm.n.e"])
        assertEquals("Ready", extras["gcm.n.title"])
        assertEquals("Flat White", extras["gcm.n.body"])
        assertEquals("https://brew.test/a.png", extras["gcm.n.image"])
        assertEquals("orders", extras["gcm.n.android_channel_id"])
        assertEquals("o-51", extras["gcm.n.tag"])
        assertEquals("OPEN", extras["gcm.n.click_action"])
        assertEquals("2", extras["gcm.n.notification_count"])
        assertEquals("2", extras["gcm.n.notification_priority"])
    }

    @Test
    fun aDataMessageIsNotMarkedAsANotification() {
        assertNull(extrasOf("""{"data":{"a":"b"}}""")["gcm.n.e"])
    }

    @Test
    fun durationsAreWholeSecondsAndNonsenseIsLeftOut() {
        assertEquals(90, FcmIntentExtras.seconds("90.5s"))
        assertNull(FcmIntentExtras.seconds("90"))
        assertNull(FcmIntentExtras.seconds("soon"))
    }

    private fun extrasOf(json: String) = FcmIntentExtras.of(PushPayload.parse(json), messageId = "lantern:1", sentAt = sentAt)
}
