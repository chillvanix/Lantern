//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** An FCM message without a target, read with FCM's own rules. */
class PushPayloadTest {
    @Test
    fun readsTheFieldsAnAppCanSee() {
        val payload = PushPayload.parse(
            """
            {
              "notification": { "title": "Your order is ready", "body": "Flat White ×2", "image": "https://brew.test/a.png" },
              "data": { "orderId": "ord_51k2m" },
              "android": {
                "priority": "HIGH", "collapse_key": "orders", "ttl": "3600s",
                "notification": { "channel_id": "orders", "tag": "order-51", "click_action": "OPEN_ORDER",
                                  "notification_count": 2, "notification_priority": "PRIORITY_HIGH" }
              }
            }
            """,
        )

        assertEquals(PushPayload.Notification("Your order is ready", "Flat White ×2", "https://brew.test/a.png"), payload.notification)
        assertEquals(mapOf("orderId" to "ord_51k2m"), payload.data)
        assertEquals("high", payload.android.priority)
        assertEquals("orders", payload.android.collapseKey)
        assertEquals("3600s", payload.android.ttl)
        val options = payload.android.notification!!
        assertEquals("orders", options.channelId)
        assertEquals("order-51", options.tag)
        assertEquals("OPEN_ORDER", options.clickAction)
        assertEquals(2, options.notificationCount)
        assertEquals("PRIORITY_HIGH", options.notificationPriority)
    }

    @Test
    fun androidNotificationFieldsTakePrecedence() {
        val payload = PushPayload.parse(
            """{"notification":{"title":"Everyone","body":"Shared"},"android":{"notification":{"title":"Android only"}}}""",
        )

        assertEquals("Android only", payload.title)
        assertEquals("Shared", payload.body)
    }

    @Test
    fun everyMemberIsOptional() {
        val payload = PushPayload.parse("{}")

        assertNull(payload.notification)
        assertTrue(payload.data.isEmpty())
        assertFalse(payload.isNotification)
    }

    @Test
    fun aMessageWithOnlyDataIsNoNotification() {
        assertFalse(PushPayload.parse("""{"data":{"sync":"orders"}}""").isNotification)
        assertTrue(PushPayload.parse("""{"notification":{"body":"Hi"}}""").isNotification)
    }

    /** A backend's real message can be pasted as it is: its target and other platforms are ignored. */
    @Test
    fun ignoresMembersForOtherPlatformsAndTheTarget() {
        val payload = PushPayload.parse("""{"token":"abc","apns":{"payload":{"aps":{}}},"notification":{"title":"Hi"}}""")

        assertEquals("Hi", payload.title)
    }

    @Test
    fun refusesWhatIsNotJson() {
        assertContains(invalid("{\"notification\":").message!!, "isn't valid JSON")
    }

    @Test
    fun refusesWhatIsNotAnObject() {
        assertContains(invalid("[1, 2]").message!!, "must be a JSON object")
    }

    /** An iOS payload pasted by mistake: `aps` is ignored, but a number in `data` is FCM's error. */
    @Test
    fun refusesDataValuesThatAreNotStrings() {
        assertEquals("Data values must be strings, as in FCM: \"count\" is 3.", invalid("""{"data":{"count":3}}""").message)
    }

    @Test
    fun refusesDataKeysFcmReserves() {
        for (key in listOf("from", "notification", "message_type", "google.sent_time", "gcm.n.title", "googleAnalytics")) {
            assertContains(invalid("""{"data":{"$key":"x"}}""").message!!, "FCM reserves it", message = key)
        }
    }

    @Test
    fun refusesKnownFieldsOfTheWrongType() {
        assertEquals("\"title\" must be a string.", invalid("""{"notification":{"title":5}}""").message)
        assertEquals("\"android\" must be an object.", invalid("""{"android":"high"}""").message)
        assertEquals("\"notification_count\" must be a whole number.", invalid("""{"android":{"notification":{"notification_count":"3"}}}""").message)
    }

    private fun invalid(json: String) = assertFailsWith<InvalidPushPayload> { PushPayload.parse(json) }
}
