//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.MessageSerializer
import dev.lantern.protocol.coding.WireDateSerializer
import dev.lantern.protocol.coding.WireUuidSerializer
import dev.lantern.protocol.coding.messageCase
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder

/** The app's log lines, from every source the SDK captures (docs/protocol.md §7.4). */
public object LogsChannel : WireChannel<LogsHostMessage, LogsDeviceMessage>(
    PluginId.Logs,
    LogsHostMessage.serializer(),
    LogsDeviceMessage.serializer(),
)

@Serializable(with = LogsHostMessageSerializer::class)
public sealed interface LogsHostMessage {
    /** Empties the app's buffer; answered with `cleared` to every host. */
    @Serializable
    public data object Clear : LogsHostMessage
}

@Serializable(with = LogsDeviceMessageSerializer::class)
public sealed interface LogsDeviceMessage {
    /** The buffered entries, in chunks: the first is `history`, the rest are `append`. */
    @Serializable
    public data class History(@SerialName("_0") public val entries: List<LogEntry>) : LogsDeviceMessage

    /** New entries, oldest first. */
    @Serializable
    public data class Append(@SerialName("_0") public val entries: List<LogEntry>) : LogsDeviceMessage

    @Serializable
    public data object Cleared : LogsDeviceMessage
}

internal object LogsHostMessageSerializer : MessageSerializer<LogsHostMessage>(
    "LogsHostMessage",
    listOf(messageCase("clear", LogsHostMessage.Clear.serializer())),
)

internal object LogsDeviceMessageSerializer : MessageSerializer<LogsDeviceMessage>(
    "LogsDeviceMessage",
    listOf(
        messageCase("history", LogsDeviceMessage.History.serializer()),
        messageCase("append", LogsDeviceMessage.Append.serializer()),
        messageCase("cleared", LogsDeviceMessage.Cleared.serializer()),
    ),
)

/** A number on the wire, `0` (debug) to `5` (fault), so hosts can compare levels. */
@Serializable(with = LogLevelSerializer::class)
public enum class LogLevel(public val wireValue: Int) {
    Debug(0),
    Info(1),
    Notice(2),
    Warning(3),
    Error(4),
    Fault(5),
}

internal object LogLevelSerializer : KSerializer<LogLevel> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("dev.lantern.LogLevel", PrimitiveKind.INT)

    override fun serialize(encoder: Encoder, value: LogLevel) = encoder.encodeInt(value.wireValue)

    override fun deserialize(decoder: Decoder): LogLevel {
        val wireValue = decoder.decodeInt()
        return LogLevel.entries.firstOrNull { it.wireValue == wireValue }
            ?: throw SerializationException("Unknown log level $wireValue")
    }
}

@Serializable
public data class LogEntry(
    @Serializable(with = WireUuidSerializer::class) public val id: Uuid,
    @Serializable(with = WireDateSerializer::class) public val date: Instant,
    public val level: LogLevel,
    public val subsystem: String,
    public val category: String,
    public val message: String,
    public val origin: Origin,
    /** `File.kt:42` of the logging call, where the SDK knows it. */
    public val location: String? = null,
) {
    /** Where the SDK picked the line up. A line is captured once, by the first source that sees it. */
    @Serializable
    public enum class Origin {
        /** The SDK's own `Lantern.log(…)`. */
        @SerialName("lantern") Lantern,

        /** Apple's unified log. */
        @SerialName("osLog") OsLog,

        /** stdout and stderr; on Android, the `System.out` and `System.err` Logcat tags. */
        @SerialName("standardOutput") StandardOutput,

        /** Android's Logcat for the app's own process. */
        @SerialName("logcat") Logcat,

        /** The Android SDK's `Timber.Tree`. */
        @SerialName("timber") Timber,
    }
}
