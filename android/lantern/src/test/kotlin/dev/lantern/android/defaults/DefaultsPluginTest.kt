//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import dev.lantern.android.runtime.PeerId
import dev.lantern.android.runtime.RecordingHub
import dev.lantern.protocol.DefaultsChannel
import dev.lantern.protocol.DefaultsDeviceMessage
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.DefaultsHostMessage
import dev.lantern.protocol.PlistValue
import java.util.Collections
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/**
 * The protocol side of preferences, against in-memory stores: what is sent, to whom, and
 * when. The stores themselves are tested against SharedPreferences and DataStore elsewhere.
 */
class DefaultsPluginTest {
    private val standard = MemoryStore()
    private val settings = MemoryStore()
    private val catalog = MemoryCatalog(mapOf(null to standard, "settings" to settings, "datastore/cache" to MemoryStore()))
    private val plugin = DefaultsPlugin(catalog, coalescing = 50.milliseconds)
    private val hub = RecordingHub()
    private val host = PeerId(1)

    @AfterTest
    fun deactivate() = runBlocking {
        plugin.deactivate()
    }

    @Test
    fun aConnectingHostGetsTheStandardSuiteSortedWithTypedValues() = runBlocking<Unit> {
        standard.values["launches"] = PlistValue.Integer(3)
        standard.values["onboarded"] = PlistValue.Bool(true)
        standard.values["item10"] = PlistValue.Long(10)
        standard.values["item2"] = PlistValue.Float(0.5f)
        standard.values["Tags"] = PlistValue.StringSet(listOf("oat"))
        plugin.activate(hub)

        plugin.peerDidConnect(host)

        val sent = hub.next()
        assertEquals(host, sent.to)
        val snapshot = assertIs<DefaultsDeviceMessage.Snapshot>(sent.message).snapshot
        assertEquals(null, snapshot.suite)
        assertEquals(listOf("item2", "item10", "launches", "onboarded", "Tags"), snapshot.entries.map(DefaultsEntry::key))
        assertEquals(PlistValue.Bool(true), snapshot.entries.single { it.key == "onboarded" }.value)
        assertEquals(listOf("datastore/cache", "settings"), snapshot.availableSuites)
    }

    @Test
    fun aFetchAnswersTheHostThatAsked() = runBlocking<Unit> {
        settings.values["theme"] = PlistValue.String("dark")
        plugin.activate(hub)

        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Fetch("settings")), from = host)

        val sent = hub.next()
        assertEquals(host, sent.to)
        val snapshot = assertIs<DefaultsDeviceMessage.Snapshot>(sent.message).snapshot
        assertEquals("settings", snapshot.suite)
        assertEquals(listOf(DefaultsEntry("theme", PlistValue.String("dark"))), snapshot.entries)
    }

    @Test
    fun aFetchedSuiteIsWatchedForEveryHost() = runBlocking<Unit> {
        plugin.activate(hub)
        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Fetch("settings")), from = host)
        hub.next() // The fetch's answer.
        settings.awaitObserved()

        settings.values["theme"] = PlistValue.String("light")
        settings.changed()

        val sent = hub.next()
        assertEquals(null, sent.to, "a change goes to every host")
        assertEquals(PlistValue.String("light"), snapshotOf(sent).entries.single().value)
    }

    @Test
    fun theStandardSuiteIsWatchedFromTheStart() = runBlocking<Unit> {
        plugin.activate(hub)
        standard.awaitObserved()

        standard.values["roast"] = PlistValue.Integer(4)
        standard.changed()

        assertEquals(PlistValue.Integer(4), snapshotOf(hub.next()).entries.single().value)
    }

    @Test
    fun aBurstOfChangesBecomesOneSnapshot() = runBlocking<Unit> {
        plugin.activate(hub)
        standard.awaitObserved()

        repeat(20) { index ->
            standard.values["key$index"] = PlistValue.Integer(index.toLong())
            standard.changed()
        }

        assertEquals(20, snapshotOf(hub.next()).entries.size)
        assertEquals(null, hub.nextOrNull(200.milliseconds), "only one snapshot for the burst")
    }

    @Test
    fun aSuiteNobodyFetchedIsNotWatched() = runBlocking<Unit> {
        plugin.activate(hub)
        standard.awaitObserved()

        assertEquals(false, settings.isObserved)
    }

    @Test
    fun aWriteIsConfirmedByTheNextSnapshot() = runBlocking<Unit> {
        plugin.activate(hub)

        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Set("volume", PlistValue.Float(0.1f), "settings")), from = host)

        assertEquals(listOf<Pair<String, PlistValue?>>("set volume" to PlistValue.Float(0.1f)), settings.writes)
        val snapshot = snapshotOf(hub.next())
        assertEquals("settings", snapshot.suite)
        assertEquals(listOf(DefaultsEntry("volume", PlistValue.Float(0.1f))), snapshot.entries)
    }

    @Test
    fun aWriteThatChangesNothingIsStillConfirmed() = runBlocking<Unit> {
        // The store reports no change for a value it already held, as SharedPreferences does.
        standard.values["theme"] = PlistValue.String("dark")
        plugin.activate(hub)

        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Set("theme", PlistValue.String("dark"))), from = host)

        assertEquals(null, snapshotOf(hub.next()).suite)
    }

    @Test
    fun aRemoveIsConfirmedByTheNextSnapshot() = runBlocking<Unit> {
        standard.values["theme"] = PlistValue.String("dark")
        plugin.activate(hub)

        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Remove("theme")), from = host)

        assertEquals(emptyList(), snapshotOf(hub.next()).entries)
    }

    @Test
    fun aRefusedWriteIsAFailureForTheHostThatAsked() = runBlocking<Unit> {
        standard.refusal = "Read-only in this test."
        plugin.activate(hub)

        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Set("launches", PlistValue.Integer(1))), from = host)

        val sent = hub.next()
        assertEquals(host, sent.to)
        assertEquals(DefaultsDeviceMessage.Failure("launches", null, "Read-only in this test."), sent.message)
        assertEquals(null, hub.nextOrNull(200.milliseconds), "nothing changed, so no snapshot")
    }

    @Test
    fun aSuiteThatCantExistIsAFailureForWritesAndEmptyForFetches() = runBlocking<Unit> {
        plugin.activate(hub)

        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Remove("x", "../escape")), from = host)
        assertIs<DefaultsDeviceMessage.Failure>(hub.next().message)

        plugin.receive(DefaultsChannel.encodeHost(DefaultsHostMessage.Fetch("../escape")), from = host)
        val snapshot = snapshotOf(hub.next())
        assertEquals("../escape", snapshot.suite)
        assertEquals(emptyList(), snapshot.entries)
    }

    @Test
    fun noSnapshotsAfterDeactivation() = runBlocking<Unit> {
        plugin.activate(hub)
        standard.awaitObserved()
        plugin.deactivate()

        standard.changed()

        assertEquals(null, hub.nextOrNull(200.milliseconds))
    }

    private fun snapshotOf(sent: RecordingHub.Sent) = assertIs<DefaultsDeviceMessage.Snapshot>(sent.message).snapshot
}

/** A suite in memory that records writes and reports changes when the test says so. */
private class MemoryStore : PreferenceStore {
    val values: MutableMap<String, PlistValue> = Collections.synchronizedMap(mutableMapOf())
    val writes: MutableList<Pair<String, PlistValue?>> = Collections.synchronizedList(mutableListOf())

    /** When set, every write is refused with this message. */
    @Volatile var refusal: String? = null

    private val changeSignal = MutableSharedFlow<Unit>(extraBufferCapacity = 64)

    fun changed() {
        changeSignal.tryEmit(Unit)
    }

    val isObserved: Boolean get() = changeSignal.subscriptionCount.value > 0

    /** A signal without anyone collecting is lost: wait for the plugin to observe first. */
    suspend fun awaitObserved() {
        withTimeout(5_000) { changeSignal.subscriptionCount.first { it > 0 } }
    }

    override suspend fun entries(): List<DefaultsEntry> = values.map { (key, value) -> DefaultsEntry(key, value) }

    override suspend fun set(key: String, value: PlistValue) {
        refusal?.let { throw PreferenceWriteException(it) }
        writes += "set $key" to value
        values[key] = value
    }

    override suspend fun remove(key: String) {
        refusal?.let { throw PreferenceWriteException(it) }
        writes += "remove $key" to null
        values.remove(key)
    }

    override val changes: Flow<Unit> = changeSignal
}

/** Any suite name is a new empty store, except [impossible] ones, which no store can have. */
private class MemoryCatalog(
    private val stores: Map<String?, PreferenceStore>,
    private val impossible: Set<String> = setOf("../escape"),
) : PreferenceCatalog {
    override fun suiteNames(): List<String> = stores.keys.filterNotNull().sorted()

    override fun store(suite: String?): PreferenceStore? = if (suite in impossible) null else stores[suite] ?: MemoryStore()
}
