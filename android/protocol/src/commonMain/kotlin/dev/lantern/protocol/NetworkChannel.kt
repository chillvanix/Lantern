//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.MessageSerializer
import dev.lantern.protocol.coding.WireDataSerializer
import dev.lantern.protocol.coding.WireDateSerializer
import dev.lantern.protocol.coding.WireDoubleSerializer
import dev.lantern.protocol.coding.WireUuidSerializer
import dev.lantern.protocol.coding.messageCase
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** HTTP traffic the app made, and the response mocks hosts give it (docs/protocol.md §7.3). */
public object NetworkChannel : WireChannel<NetworkHostMessage, NetworkDeviceMessage>(
    PluginId.Network,
    NetworkHostMessage.serializer(),
    NetworkDeviceMessage.serializer(),
)

@Serializable(with = NetworkHostMessageSerializer::class)
public sealed interface NetworkHostMessage {
    /** Empties the app's record; answered with `cleared` to every host. */
    @Serializable
    public data object Clear : NetworkHostMessage

    /**
     * Replaces this host's mock rules. Sent on connect and on every change, only to apps
     * listing [AppCapability.RESPONSE_MOCKS]; dropped when the host disconnects.
     */
    @Serializable
    public data class SetMocks(@SerialName("_0") public val rules: List<MockRule>) : NetworkHostMessage
}

@Serializable(with = NetworkDeviceMessageSerializer::class)
public sealed interface NetworkDeviceMessage {
    /** What was recorded before the host connected, in chunks: the first is `history`. */
    @Serializable
    public data class History(@SerialName("_0") public val transactions: List<HttpTransaction>) : NetworkDeviceMessage

    /** New or changed transactions; hosts upsert them by id. */
    @Serializable
    public data class Update(@SerialName("_0") public val transactions: List<HttpTransaction>) : NetworkDeviceMessage

    @Serializable
    public data object Cleared : NetworkDeviceMessage
}

internal object NetworkHostMessageSerializer : MessageSerializer<NetworkHostMessage>(
    "NetworkHostMessage",
    listOf(
        messageCase("clear", NetworkHostMessage.Clear.serializer()),
        messageCase("setMocks", NetworkHostMessage.SetMocks.serializer()),
    ),
)

internal object NetworkDeviceMessageSerializer : MessageSerializer<NetworkDeviceMessage>(
    "NetworkDeviceMessage",
    listOf(
        messageCase("history", NetworkDeviceMessage.History.serializer()),
        messageCase("update", NetworkDeviceMessage.Update.serializer()),
        messageCase("cleared", NetworkDeviceMessage.Cleared.serializer()),
    ),
)

/** One request and, once it finished, its response. Sent `pending` first, then again when done. */
@Serializable
public data class HttpTransaction(
    @Serializable(with = WireUuidSerializer::class) public val id: Uuid,
    @Serializable(with = WireDateSerializer::class) public val startDate: Instant,
    /** Absolute, as sent, percent-encoding intact. */
    public val url: String,
    public val method: String,
    /** In order; names may repeat. */
    public val requestHeaders: List<HttpHeader> = emptyList(),
    public val requestBody: HttpBody? = null,
    public val state: State = State.Pending,
    public val statusCode: Int? = null,
    public val responseHeaders: List<HttpHeader> = emptyList(),
    public val responseBody: HttpBody? = null,
    /** Why it failed. */
    public val errorDescription: String? = null,
    /** Seconds, once finished. */
    @Serializable(with = WireDoubleSerializer::class) public val duration: Double? = null,
    /** On a redirect the app followed: where the next hop went (that hop is its own transaction). */
    public val redirectedTo: String? = null,
    /** The [MockRule] that answered instead of the network. */
    @SerialName("mockRuleID") @Serializable(with = WireUuidSerializer::class) public val mockRuleId: Uuid? = null,
) {
    @Serializable
    public enum class State {
        @SerialName("pending") Pending,
        @SerialName("completed") Completed,
        @SerialName("failed") Failed,
    }
}

@Serializable
public data class HttpHeader(public val name: String, public val value: String) {
    public companion object {
        /** What an SDK records instead of a redacted header's value. */
        public const val REDACTED_VALUE: String = "<redacted by Lantern>"
    }
}

/** A captured body: [data] is at most the app's capture limit, [totalSize] the real size. */
@Serializable
public data class HttpBody(
    @Serializable(with = WireDataSerializer::class) public val data: ByteString,
    public val totalSize: Long,
    public val contentType: String? = null,
) {
    public val isTruncated: Boolean get() = data.size < totalSize
}
