//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.RemoteMessage
import dev.lantern.android.InstrumentedHost
import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.NotificationPermission
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.PushChannel
import dev.lantern.protocol.PushDelivery
import dev.lantern.protocol.PushDeliveryResult
import dev.lantern.protocol.PushDeviceMessage
import dev.lantern.protocol.PushHostMessage
import dev.lantern.protocol.PushStatus
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.uuid.Uuid
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.runner.RunWith

/**
 * The push inspector on a real Android, through the SDK's socket: status, clearing, and
 * delivery both ways — into a real `FirebaseMessagingService` through Firebase's own
 * machinery, and, for an app without Firebase, as a notification Lantern posts.
 */
@RunWith(AndroidJUnit4::class)
class PushOverSocketTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val connection = InstrumentedHost.connect(context)
    private val pushMessages = Channel<PushDeviceMessage>(Channel.UNLIMITED)
    private val appFrames = Channel<Envelope>(Channel.UNLIMITED)

    /** Reads the connection on its own, keeping the frames these tests look at. */
    private val reading = CoroutineScope(Dispatchers.IO).apply {
        launch {
            connection.incoming.collect { envelope ->
                when (envelope.plugin) {
                    PluginId.Push -> pushMessages.send(PushChannel.decodeDevice(envelope))
                    PluginId.App -> appFrames.send(envelope)
                    else -> Unit
                }
            }
        }
    }

    /** Firebase's receiver: disabled, the app is one without Firebase Messaging. */
    private val firebaseReceiver = ComponentName(context, "com.google.firebase.iid.FirebaseInstanceIdReceiver")

    @BeforeTest
    fun setUp() {
        InstrumentationRegistry.getInstrumentation().uiAutomation
            .grantRuntimePermission(context.packageName, Manifest.permission.POST_NOTIFICATIONS)
        // The test APK has no google-services.json; Firebase only needs to be initialized to deliver.
        if (FirebaseApp.getApps(context).isEmpty()) FirebaseApp.initializeApp(context, TEST_FIREBASE_OPTIONS)
        manager.cancelAll()
        while (RecordingMessagingService.received.tryReceive().isSuccess) Unit
    }

    @AfterTest
    fun cleanUp() {
        setFirebaseInstalled(true)
        manager.cancelAll()
        reading.cancel()
        connection.close()
    }

    @Test
    fun theAppDeliversPushesItself() = runBlocking<Unit> {
        val hello = withTimeout(10_000) { appFrames.receive() }
        val info = (AppChannel.decodeDevice(hello) as AppDeviceMessage.Hello).appInfo

        assertContains(info.plugins, PluginId.Push)
        assertContains(info.capabilities.orEmpty(), AppCapability.PUSH_DELIVERY)
    }

    @Test
    fun aHostGetsTheStatusOnConnect() = runBlocking<Unit> {
        val status = nextStatus()

        assertEquals(NotificationPermission.Granted, status.notificationPermission)
        assertEquals(PushStatus.Authorization.Authorized, status.authorization)
        assertTrue(status.isRegisteredForRemoteNotifications, "Firebase Messaging is in the app, with auto-init on")
    }

    @Test
    fun aDataMessageReachesTheAppsMessagingService() = runBlocking<Unit> {
        nextStatus()
        val id = deliver("""{"data":{"orderId":"ord_51k2m"},"android":{"priority":"high"}}""")

        val outcome = nextDelivery(id).outcome
        assertEquals(PushDeliveryResult.Outcome.MessagingService(RecordingMessagingService::class.java.name), outcome)
        val message = withTimeout(15_000) { RecordingMessagingService.received.receive() }
        assertEquals(mapOf("orderId" to "ord_51k2m"), message.data)
        assertEquals("lantern", message.from)
        assertTrue(message.messageId!!.startsWith("lantern:"))
        assertEquals(RemoteMessage.PRIORITY_HIGH, message.priority)
    }

    @Test
    fun withoutFirebaseAPushIsShownAsANotification() = runBlocking<Unit> {
        setFirebaseInstalled(false)
        nextStatus()

        val id = deliver(
            """{"notification":{"title":"Your order is ready","body":"Flat White ×2"},"data":{"orderId":"ord_51k2m"},
               "android":{"notification":{"channel_id":"a channel the app never made"}}}""",
        )

        val outcome = assertIs<PushDeliveryResult.Outcome.LocalNotification>(nextDelivery(id).outcome)
        val shown = nextStatus().delivered.single { it.id == outcome.notificationId }
        assertEquals("Your order is ready", shown.title)
        assertEquals("Flat White ×2", shown.body)
        assertEquals(LocalNotifier.CHANNEL_ID, shown.channelId)
        assertEquals("""{"orderId":"ord_51k2m"}""", shown.userInfoJson)
        assertTrue(shown.isRemote)
    }

    @Test
    fun aTaggedPushReplacesTheEarlierOne() = runBlocking<Unit> {
        setFirebaseInstalled(false)
        nextStatus()
        val tagged = """{"notification":{"title":"Olena","body":"%s"},"android":{"notification":{"tag":"chat-olena"}}}"""

        deliver(tagged.format("On my way")).let { nextDelivery(it) }
        nextStatus()
        deliver(tagged.format("Here!")).let { nextDelivery(it) }

        val shown = nextStatus().delivered
        assertEquals(listOf("chat-olena:0"), shown.map { it.id })
        assertEquals("Here!", shown.single().body)
    }

    @Test
    fun withoutFirebaseADataOnlyMessageFailsAndSaysWhy() = runBlocking<Unit> {
        setFirebaseInstalled(false)
        nextStatus()

        val id = deliver("""{"data":{"sync":"orders"}}""")

        val outcome = assertIs<PushDeliveryResult.Outcome.Failed>(nextDelivery(id).outcome)
        assertContains(outcome.reason, "FirebaseMessagingService")
    }

    @Test
    fun clearDeliveredEmptiesTheShade() = runBlocking<Unit> {
        setFirebaseInstalled(false)
        nextStatus()
        nextDelivery(deliver("""{"notification":{"title":"One"}}"""))
        assertEquals(1, nextStatus().delivered.size)

        connection.send(PushChannel.encodeHost(PushHostMessage.ClearDelivered))

        assertEquals(emptyList(), nextStatus().delivered)
    }

    private fun setFirebaseInstalled(installed: Boolean) {
        val state = if (installed) PackageManager.COMPONENT_ENABLED_STATE_DEFAULT else PackageManager.COMPONENT_ENABLED_STATE_DISABLED
        context.packageManager.setComponentEnabledSetting(firebaseReceiver, state, PackageManager.DONT_KILL_APP)
    }

    private suspend fun deliver(payload: String): Uuid {
        val id = Uuid.random()
        connection.send(PushChannel.encodeHost(PushHostMessage.Deliver(PushDelivery(id, payload))))
        return id
    }

    private suspend fun nextStatus(): PushStatus = withTimeout(10_000) {
        while (true) {
            val message = pushMessages.receive()
            if (message is PushDeviceMessage.Status) return@withTimeout message.status
        }
        error("unreachable")
    }

    private suspend fun nextDelivery(id: Uuid): PushDeliveryResult = withTimeout(15_000) {
        while (true) {
            val message = pushMessages.receive()
            if (message is PushDeviceMessage.Delivery && message.result.id == id) return@withTimeout message.result
        }
        error("unreachable")
    }

    private companion object {
        /** A Firebase app that exists only on this device: nothing here reaches Google. */
        val TEST_FIREBASE_OPTIONS: FirebaseOptions = FirebaseOptions.Builder()
            .setApplicationId("1:000000000000:android:0000000000000000")
            .setProjectId("lantern-tests")
            .setApiKey("lantern-tests-no-key")
            .setGcmSenderId("000000000000")
            .build()
    }
}
