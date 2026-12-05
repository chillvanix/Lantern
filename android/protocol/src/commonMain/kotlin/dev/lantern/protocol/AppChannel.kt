//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.MessageSerializer
import dev.lantern.protocol.coding.WireDataSerializer
import dev.lantern.protocol.coding.WireDateSerializer
import dev.lantern.protocol.coding.WireUuidSerializer
import dev.lantern.protocol.coding.messageCase
import kotlin.jvm.JvmInline
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * The handshake (docs/protocol.md §6). The host speaks first:
 *
 * ```
 * host → app   hello(hostName, protocolVersion)
 * app  → host  hello(AppInfo), then each plugin's state     when the versions match
 * app  → host  incompatible(Incompatibility), then closes   when they don't
 * ```
 *
 * These messages are how two versions find out they disagree, so their shape never
 * changes: fields may be added as optional, never removed or retyped.
 */
public object AppChannel : WireChannel<AppHostMessage, AppDeviceMessage>(
    PluginId.App,
    AppHostMessage.serializer(),
    AppDeviceMessage.serializer(),
)

@Serializable(with = AppHostMessageSerializer::class)
public sealed interface AppHostMessage {
    @Serializable
    public data class Hello(public val hostName: String, public val protocolVersion: Int) : AppHostMessage
}

@Serializable(with = AppDeviceMessageSerializer::class)
public sealed interface AppDeviceMessage {
    @Serializable
    public data class Hello(@SerialName("_0") public val appInfo: AppInfo) : AppDeviceMessage

    @Serializable
    public data class Incompatible(@SerialName("_0") public val incompatibility: Incompatibility) : AppDeviceMessage
}

internal object AppHostMessageSerializer : MessageSerializer<AppHostMessage>(
    "AppHostMessage",
    listOf(messageCase("hello", AppHostMessage.Hello.serializer())),
)

internal object AppDeviceMessageSerializer : MessageSerializer<AppDeviceMessage>(
    "AppDeviceMessage",
    listOf(
        messageCase("hello", AppDeviceMessage.Hello.serializer()),
        messageCase("incompatible", AppDeviceMessage.Incompatible.serializer()),
    ),
)

public object Handshake {
    /** How long an app waits for the host's hello before it drops the connection. */
    public val appTimeout: Duration = 3.seconds

    /** How long a host waits for the app's hello. */
    public val hostTimeout: Duration = 5.seconds

    /** Versions must match exactly while the protocol is below 1.0. */
    public fun isCompatible(host: Int, app: Int): Boolean = host == app
}

/** What an app tells a host it can't talk to — enough to say which side to update. */
@Serializable
public data class Incompatibility(
    public val appName: String,
    @SerialName("bundleID") public val bundleId: String,
    public val sdkVersion: String,
    public val appProtocolVersion: Int,
    public val hostProtocolVersion: Int,
)

/** Who the app is: sent in the app's `hello` (docs/protocol.md §7.1). */
@Serializable
public data class AppInfo(
    /** Unique per app process; a host keeps one connection per session. */
    @SerialName("sessionID") @Serializable(with = WireUuidSerializer::class) public val sessionId: Uuid,
    public val appName: String,
    /** The bundle identifier, or an Android app's `applicationId`. */
    @SerialName("bundleID") public val bundleId: String,
    public val appVersion: String,
    public val buildNumber: String,
    public val deviceName: String,
    public val deviceModel: String,
    public val systemName: String,
    public val systemVersion: String,
    /** An iOS Simulator or an Android emulator. */
    public val isSimulator: Boolean,
    @Serializable(with = WireDateSerializer::class) public val launchDate: Instant,
    /** The absolute path of the files root `""` on the device. */
    public val sandboxPath: String,
    public val sdkVersion: String,
    public val protocolVersion: Int,
    /** Enabled plugins; a host hides the tools of the others. */
    public val plugins: List<PluginId>,
    /** A PNG of the app icon. */
    @Serializable(with = WireDataSerializer::class) public val icon: ByteString? = null,
    /** An iOS Simulator's UDID, for `simctl`. */
    @SerialName("simulatorUDID") public val simulatorUdid: String? = null,
    /** The usual suspects in date and currency bugs. */
    public val locale: String? = null,
    public val timeZone: String? = null,
    /** The SDK-free Simulator library rather than the SDK. */
    public val isInjected: Boolean? = null,
    /** See [AppCapability]. */
    public val capabilities: List<String>? = null,
    /**
     * Every protocol 3 app sends it; optional so that a host can still read an older app's
     * hello far enough to say it's too old. Missing means an Apple platform.
     */
    public val platform: Platform? = null,
)

/** The operating system an app runs on. Open-ended like [PluginId]: an unknown one is still shown. */
@Serializable
@JvmInline
public value class Platform(public val rawValue: String) {
    override fun toString(): String = rawValue

    public companion object {
        public val IOS: Platform = Platform("ios")
        public val MacOS: Platform = Platform("macos")
        public val TvOS: Platform = Platform("tvos")
        public val VisionOS: Platform = Platform("visionos")
        public val Android: Platform = Platform("android")
    }
}

/** Behaviour beyond the plugins themselves, listed in [AppInfo.capabilities] (docs/protocol.md §8). */
public object AppCapability {
    /** Applies `network.setMocks`. */
    public const val RESPONSE_MOCKS: String = "network.mocks"

    /** Delivers `push.deliver` itself (Android, where a host has nothing like `simctl push`). */
    public const val PUSH_DELIVERY: String = "push.deliver"
}
