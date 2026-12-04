//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Process
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.preferencesDataStoreFile
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lantern.android.runtime.LocalWireSocket
import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.AppHostMessage
import dev.lantern.protocol.DefaultsChannel
import dev.lantern.protocol.DefaultsDeviceMessage
import dev.lantern.protocol.DefaultsHostMessage
import dev.lantern.protocol.DefaultsSnapshot
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.FilesChannel
import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.PlistValue
import dev.lantern.protocol.PluginId
import dev.lantern.transport.WireConnection
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.runner.RunWith

/**
 * The defaults and files inspectors end to end, the way a host uses them: through the SDK
 * that AndroidX Startup started in this process, over its abstract socket and the real wire
 * format.
 */
@RunWith(AndroidJUnit4::class)
class InspectorsOverSocketTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val suffix = System.nanoTime()
    private val suite = "lantern.socket.$suffix"
    private val dataStoreScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val connection = connect()

    @AfterTest
    fun cleanUp() {
        connection.close()
        dataStoreScope.cancel()
        context.deleteSharedPreferences(suite)
    }

    @Test
    fun aHostGetsTheStandardSuiteAndTheSandboxOnConnect() = runBlocking<Unit> {
        val hello = assertIs<AppDeviceMessage.Hello>(AppChannel.decodeDevice(next(PluginId.App)))
        assertContains(hello.appInfo.plugins, PluginId.Defaults)
        assertContains(hello.appInfo.plugins, PluginId.Files)

        val defaults = assertIs<DefaultsDeviceMessage.Snapshot>(DefaultsChannel.decodeDevice(next(PluginId.Defaults)))
        assertEquals(null, defaults.snapshot.suite)
        val files = assertIs<FilesDeviceMessage.Listing>(FilesChannel.decodeDevice(next(PluginId.Files)))
        assertEquals("", files.listing.path)
    }

    @Test
    fun aHostEditsSharedPreferencesWithTypeFidelity() = runBlocking<Unit> {
        val preferences = context.getSharedPreferences(suite, Context.MODE_PRIVATE)
        preferences.edit().putInt("launches", 1).commit()
        sendDefaults(DefaultsHostMessage.Fetch(suite))
        assertEquals(PlistValue.Integer(1), nextSnapshot(suite).value("launches"))

        sendDefaults(DefaultsHostMessage.Set("launches", PlistValue.Long(5_000_000_000), suite))
        assertEquals(PlistValue.Long(5_000_000_000), nextSnapshot(suite).value("launches"))
        assertEquals(5_000_000_000, preferences.getLong("launches", 0))

        // A change the app makes reaches the host by itself: the suite is watched.
        preferences.edit().putFloat("volume", 0.25f).commit()
        assertEquals(PlistValue.Float(0.25f), nextSnapshot(suite) { it.value("volume") != null }.value("volume"))
    }

    @Test
    fun aHostIsToldWhyAWriteWasRefused() = runBlocking<Unit> {
        sendDefaults(DefaultsHostMessage.Set("launches", PlistValue.Integer(1L shl 32), suite))

        val failure = nextDefaults<DefaultsDeviceMessage.Failure>()
        assertEquals("launches", failure.key)
        assertEquals(suite, failure.suite)
        assertContains(failure.message, "doesn't fit in an integer")
    }

    @Test
    fun aHostEditsARegisteredDataStore() = runBlocking<Unit> {
        val name = "socket_$suffix"
        val dataStore = PreferenceDataStoreFactory.create(scope = dataStoreScope) { context.preferencesDataStoreFile(name) }
        Lantern.registerDataStore(name, dataStore)
        try {
            sendDefaults(DefaultsHostMessage.Set("volume", PlistValue.Float(0.75f), "datastore/$name"))

            assertEquals(PlistValue.Float(0.75f), nextSnapshot("datastore/$name").value("volume"))
            assertEquals(0.75f, dataStore.data.first()[floatPreferencesKey("volume")])
        } finally {
            context.preferencesDataStoreFile(name).delete()
        }
    }

    @Test
    fun aHostDownloadsAFileInChunks() = runBlocking<Unit> {
        val file = File(context.filesDir, "lantern-socket-$suffix.bin")
        val original = ByteArray(5 * 1024 * 1024) { (it * 7).toByte() }
        file.writeBytes(original)
        try {
            sendFiles(FilesHostMessage.ReadChunk("files/${file.name}", offset = 0))
            val first = assertIs<FilesDeviceMessage.Chunk>(FilesChannel.decodeDevice(nextFilesReply())).chunk
            sendFiles(FilesHostMessage.ReadChunk("files/${file.name}", offset = first.data.size.toLong()))
            val second = assertIs<FilesDeviceMessage.Chunk>(FilesChannel.decodeDevice(nextFilesReply())).chunk

            assertEquals(original.size, first.data.size + second.data.size)
            assertEquals(true, second.isLast)
        } finally {
            file.delete()
        }
    }

    // MARK: - A minimal host

    private fun connect(): WireConnection {
        val socket = LocalSocket().apply {
            connect(LocalSocketAddress(LanternService.androidSocketName(context.packageName, Process.myPid())))
        }
        val connection = WireConnection(LocalWireSocket(socket))
        runBlocking {
            connection.send(AppChannel.encodeHost(AppHostMessage.Hello("Instrumented host", LanternService.PROTOCOL_VERSION)))
        }
        return connection
    }

    private suspend fun sendDefaults(message: DefaultsHostMessage) = connection.send(DefaultsChannel.encodeHost(message))

    private suspend fun sendFiles(message: FilesHostMessage) = connection.send(FilesChannel.encodeHost(message))

    /** The next frame for [plugin]; frames for other plugins are skipped. */
    private suspend fun next(plugin: PluginId): Envelope =
        withTimeout(10_000) { connection.incoming.first { it.plugin == plugin } }

    /** The next files reply after the initial listing of the sandbox. */
    private suspend fun nextFilesReply(): Envelope = withTimeout(10_000) {
        connection.incoming.first { envelope ->
            envelope.plugin == PluginId.Files &&
                (FilesChannel.decodeDevice(envelope) as? FilesDeviceMessage.Listing)?.listing?.path != ""
        }
    }

    private suspend inline fun <reified M : DefaultsDeviceMessage> nextDefaults(): M = withTimeout(10_000) {
        connection.incoming.first { it.plugin == PluginId.Defaults && DefaultsChannel.decodeDevice(it) is M }
            .let { DefaultsChannel.decodeDevice(it) as M }
    }

    /** The next snapshot of [suite] that satisfies [condition]; snapshots of other suites are skipped. */
    private suspend fun nextSnapshot(suite: String, condition: (DefaultsSnapshot) -> Boolean = { true }): DefaultsSnapshot =
        withTimeout(10_000) {
            connection.incoming.first { envelope ->
                envelope.plugin == PluginId.Defaults &&
                    (DefaultsChannel.decodeDevice(envelope) as? DefaultsDeviceMessage.Snapshot)?.snapshot
                        ?.let { it.suite == suite && condition(it) } == true
            }.let { assertIs<DefaultsDeviceMessage.Snapshot>(DefaultsChannel.decodeDevice(it)).snapshot }
        }

    private fun DefaultsSnapshot.value(key: String): PlistValue? = entries.firstOrNull { it.key == key }?.value
}
