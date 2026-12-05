//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.host.agent.AgentBundle
import dev.lantern.host.agent.AgentException
import dev.lantern.host.agent.AgentLauncher
import dev.lantern.protocol.AppInfo
import dev.lantern.protocol.DefaultsChannel
import dev.lantern.protocol.DefaultsDeviceMessage
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.HttpTransaction
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.NetworkChannel
import dev.lantern.protocol.NetworkDeviceMessage
import dev.lantern.protocol.PlistValue
import dev.lantern.protocol.PluginId
import dev.lantern.transport.WireConnection
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlin.uuid.Uuid
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.firstOrNull
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking

/**
 * Lantern's agent in Brew NoSDK, an app with no Lantern code at all, from this machine over adb
 * as a host uses it: relaunched or attached through [AgentLauncher], the app shows a host its
 * preferences, its Logcat and its OkHttp calls. Also the agent's two refusals: an app that
 * isn't debuggable, and an app that embeds the SDK, which wins.
 */
class AndroidAgentDeviceTest {
    private val device = DemoDevice()
    private val launcher = AgentLauncher(device.adb, AgentBundle(File(property("lantern.agent.bundle"))))
    private val connections = mutableListOf<WireConnection>()

    @AfterTest
    fun disconnect() {
        connections.forEach(WireConnection::close)
        device.close()
    }

    @Test
    fun aRelaunchedAppShowsItsPreferencesLogsAndNetwork() = runBlocking<Unit> {
        device.install(property("lantern.demoNoSdk.debugApk"))

        launcher.relaunch(device.serial, NO_SDK)

        val inspected = Inspected()
        val appInfo = connect(NO_SDK) { envelope ->
            with(inspected.take(envelope)) { sawLaunch && sawStart && sawMenuFinish }
        }
        assertEquals(listOf(PluginId.Defaults, PluginId.Network, PluginId.Logs, PluginId.Files, PluginId.Push), appInfo.plugins)
        assertEquals(NO_SDK, appInfo.bundleId)

        // Brew NoSDK counts its launch, logs its start and loads its menu as it opens: the
        // agent must have been in place before Application.onCreate to see all three.
        val launches = assertNotNull(inspected.launchCount, "the launch count in the standard preferences")
        assertTrue(launches >= 1)
        val started = inspected.logs.values.single { it.message == "Brew NoSDK started" }
        assertEquals(LogEntry.Origin.Logcat to "Brew", started.origin to started.category)
        assertEquals(NO_SDK, started.subsystem)
        val menu = assertNotNull(inspected.menuRequest, "the menu request, made with the OkHttpClient() built in onCreate")
        assertEquals("GET", menu.method)
        assertContains(menu.requestHeaders.map { it.name to it.value }, "Accept" to "application/json")
        // Answered or failed, depending on the emulator's internet: recorded to the end either way.
        assertTrue(menu.state != HttpTransaction.State.Pending)
    }

    @Test
    fun anAgentAttachedToARunningAppStartsLanternAtOnce() = runBlocking<Unit> {
        device.install(property("lantern.demoNoSdk.debugApk"))
        device.adb.shell(device.serial, "am start -S -W -n $NO_SDK/$NO_SDK_ACTIVITY")
        val pid = assertNotNull(device.pidOf(NO_SDK))
        assertTrue(device.adb.lanternSockets(device.serial).none { it.packageName == NO_SDK }, "no Lantern before the agent")

        launcher.attach(device.serial, NO_SDK)

        // The menu loaded before the agent came, through a client built before it: not recorded.
        val inspected = Inspected()
        connect(NO_SDK) { envelope -> inspected.take(envelope).sawLaunch }
        assertEquals(pid, device.pidOf(NO_SDK), "attached, not restarted")
        assertNotNull(inspected.launchCount)
    }

    @Test
    fun anAppThatIsNotDebuggableIsRefusedWithTheReason() {
        device.install(property("lantern.demoNoSdk.nonDebuggableApk"))

        val refusal = assertFailsWith<AgentException> { launcher.relaunch(device.serial, NO_SDK_NOT_DEBUGGABLE) }

        assertEquals(
            "$NO_SDK_NOT_DEBUGGABLE isn't debuggable. Lantern runs only in debuggable builds, such as a debug build type; " +
                "install one, or add the Lantern SDK to it.",
            refusal.message,
        )
        assertFalse(NO_SDK_NOT_DEBUGGABLE in launcher.debuggableApps(device.serial))
    }

    @Test
    fun theEmbeddedSdkWinsOverTheAgent() = runBlocking<Unit> {
        device.install(property("lantern.demoNoSdk.withSdkApk"))

        launcher.relaunch(device.serial, NO_SDK_WITH_SDK)

        // The app answers, through the SDK it was built with…
        connect(NO_SDK_WITH_SDK) { true }
        // …and the agent said why it kept out.
        val pid = assertNotNull(device.pidOf(NO_SDK_WITH_SDK))
        val agentLines = device.adb.shell(device.serial, "logcat -d --pid=$pid -s Lantern")
        assertContains(agentLines, "This app embeds the Lantern SDK, which starts by itself; Lantern's agent stays off.")
        assertFalse("Lantern's agent started Lantern" in agentLines)
    }

    @Test
    fun theAppIsListedAmongTheDebuggableApps() {
        device.install(property("lantern.demoNoSdk.debugApk"))

        assertContains(launcher.debuggableApps(device.serial), NO_SDK)
    }

    /**
     * Connects to [packageName]'s Lantern as a host does and hands every frame to [handle] —
     * those that came before the hello first — until it returns true. Returns the app's hello.
     *
     * A read blocks in the socket, where cancelling can't reach it, so the time limit closes
     * the connection instead; the test then fails with what it did see.
     */
    private suspend fun connect(packageName: String, handle: (Envelope) -> Boolean): AppInfo = coroutineScope {
        val connection = device.connect(device.findSocket(packageName)).also(connections::add)
        val timeLimit = launch {
            delay(30.seconds)
            connection.close()
        }
        try {
            val hello = assertIs<HandshakeResult.Connected>(HostHandshake.perform(connection, hostName = "Lantern agent device test"))
            if (hello.earlyFrames.none(handle)) {
                connection.incoming.firstOrNull(handle) // null once the time limit closed it: the caller's checks say what is missing
            }
            hello.appInfo
        } finally {
            timeLimit.cancel()
        }
    }

    /** What a host has seen of Brew NoSDK so far, and whether that is all the test waits for. */
    private class Inspected {
        var launchCount: Long? = null
        val logs = mutableMapOf<Uuid, LogEntry>()
        var menuRequest: HttpTransaction? = null

        val sawLaunch: Boolean get() = launchCount != null
        val sawStart: Boolean get() = logs.values.any { it.message == "Brew NoSDK started" }
        val sawMenuFinish: Boolean get() = menuRequest?.state?.let { it != HttpTransaction.State.Pending } == true

        /** Takes in one frame and returns itself, for the caller to ask what it has seen. */
        fun take(envelope: Envelope): Inspected {
            when (envelope.plugin) {
                PluginId.Defaults -> (DefaultsChannel.decodeDevice(envelope) as? DefaultsDeviceMessage.Snapshot)
                    ?.snapshot?.entries?.firstOrNull { it.key == "launchCount" }
                    ?.let { launchCount = (it.value as? PlistValue.Integer)?.value }
                PluginId.Logs -> when (val message = LogsChannel.decodeDevice(envelope)) {
                    is LogsDeviceMessage.History -> message.entries
                    is LogsDeviceMessage.Append -> message.entries
                    LogsDeviceMessage.Cleared -> emptyList()
                }.forEach { logs[it.id] = it } // by id, as hosts merge history and appends
                PluginId.Network -> when (val message = NetworkChannel.decodeDevice(envelope)) {
                    is NetworkDeviceMessage.History -> message.transactions
                    is NetworkDeviceMessage.Update -> message.transactions
                    NetworkDeviceMessage.Cleared -> emptyList()
                }.lastOrNull { it.url == MENU_URL }?.let { menuRequest = it }
                else -> Unit
            }
            return this
        }
    }

    private companion object {
        const val NO_SDK = "dev.lantern.demo.nosdk"
        const val NO_SDK_NOT_DEBUGGABLE = "$NO_SDK.nondebuggable"
        const val NO_SDK_WITH_SDK = "$NO_SDK.withsdk"
        const val NO_SDK_ACTIVITY = "dev.lantern.demo.nosdk.MainActivity"
        const val MENU_URL = "https://dummyjson.com/recipes?limit=5&select=name,cuisine,rating"

        fun property(name: String): String = checkNotNull(System.getProperty(name)) { "Run through Gradle (:host:deviceTest), which passes $name" }
    }
}
