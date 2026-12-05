//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.MessageSerializer
import dev.lantern.protocol.coding.messageCase
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * An app's key-value preferences (docs/protocol.md §7.2). A *suite* is one store of them:
 *
 * - Apple: `null` is `UserDefaults.standard`; a name is a `UserDefaults(suiteName:)` suite.
 * - Android: `null` is the default `SharedPreferences` file (`<package>_preferences`), a
 *   name is another `shared_prefs/<name>.xml`, and `datastore/<name>` is the DataStore file
 *   `files/datastore/<name>.preferences_pb`. Android forbids `/` in a `SharedPreferences`
 *   name, so the two can't clash.
 */
public object DefaultsChannel : WireChannel<DefaultsHostMessage, DefaultsDeviceMessage>(
    PluginId.Defaults,
    DefaultsHostMessage.serializer(),
    DefaultsDeviceMessage.serializer(),
)

@Serializable(with = DefaultsHostMessageSerializer::class)
public sealed interface DefaultsHostMessage {
    /** A snapshot of the suite for this host; from then on the app watches the suite for every host. */
    @Serializable
    public data class Fetch(public val suite: String? = null) : DefaultsHostMessage

    @Serializable
    public data class Set(public val key: String, public val value: PlistValue, public val suite: String? = null) : DefaultsHostMessage

    @Serializable
    public data class Remove(public val key: String, public val suite: String? = null) : DefaultsHostMessage
}

@Serializable(with = DefaultsDeviceMessageSerializer::class)
public sealed interface DefaultsDeviceMessage {
    @Serializable
    public data class Snapshot(@SerialName("_0") public val snapshot: DefaultsSnapshot) : DefaultsDeviceMessage

    /**
     * A `set` or `remove` the app couldn't carry out: a kind the store can't hold, an
     * integer that doesn't fit, a read-only DataStore file. Apple's `UserDefaults` never fails.
     */
    @Serializable
    public data class Failure(public val key: String, public val suite: String? = null, public val message: String) :
        DefaultsDeviceMessage
}

internal object DefaultsHostMessageSerializer : MessageSerializer<DefaultsHostMessage>(
    "DefaultsHostMessage",
    listOf(
        messageCase("fetch", DefaultsHostMessage.Fetch.serializer()),
        messageCase("set", DefaultsHostMessage.Set.serializer()),
        messageCase("remove", DefaultsHostMessage.Remove.serializer()),
    ),
)

internal object DefaultsDeviceMessageSerializer : MessageSerializer<DefaultsDeviceMessage>(
    "DefaultsDeviceMessage",
    listOf(
        messageCase("snapshot", DefaultsDeviceMessage.Snapshot.serializer()),
        messageCase("failure", DefaultsDeviceMessage.Failure.serializer()),
    ),
)

/** A whole suite, never a diff. */
@Serializable
public data class DefaultsSnapshot(
    public val suite: String? = null,
    /** The app's own keys, sorted by key. */
    public val entries: List<DefaultsEntry>,
    /** Every suite a host can fetch besides the standard one, sorted. */
    public val availableSuites: List<String>,
)

@Serializable
public data class DefaultsEntry(public val key: String, public val value: PlistValue)
