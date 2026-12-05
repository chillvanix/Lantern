//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.fixtures

import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.AppHostMessage
import dev.lantern.protocol.AppInfo
import dev.lantern.protocol.DefaultsChannel
import dev.lantern.protocol.DefaultsDeviceMessage
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.DefaultsHostMessage
import dev.lantern.protocol.DefaultsSnapshot
import dev.lantern.protocol.Incompatibility
import dev.lantern.protocol.Platform
import dev.lantern.protocol.PlistValue
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.fixtures.ProtocolSample.Companion.device
import dev.lantern.protocol.fixtures.ProtocolSample.Companion.host
import kotlin.io.encoding.Base64
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString

/**
 * Every fixture rebuilt from Kotlin values: the same samples as the Swift side's
 * Tests/LanternKitTests/Protocol/ProtocolSamples*.swift, from which the fixtures are
 * recorded. Encoding these must give the fixtures — the "model → encode" half of
 * docs/protocol.md §13 — so a Kotlin model that drops a field, renames one or writes a
 * type differently fails here even when it would read the fixture back faithfully.
 */
internal object ProtocolSamples {
    val all: List<ProtocolSample> by lazy { app + defaults + StreamSamples.network + StreamSamples.logs + StreamSamples.files + StreamSamples.push }

    // MARK: - Shared values

    /** 2026-12-04 09:41:00 UTC, plus [milliseconds]. */
    fun date(milliseconds: Long = 0): Instant = Instant.fromEpochMilliseconds(1_796_377_260_000 + milliseconds)

    fun id(text: String): Uuid = Uuid.parse(text.lowercase())

    /** A real 1×1 PNG: binary bytes that are not UTF-8. */
    val png = ByteString(
        Base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="),
    )

    /** Every byte value once. */
    val allBytes = ByteString(ByteArray(256) { it.toByte() })

    /** Cyrillic, an emoji with a skin-tone modifier, Arabic, CJK, quotes, a backslash, a slash, a tab and a newline. */
    const val UNICODE = "Привіт 👋🏽 مرحبا 你好 — \"quoted\" \\ back/slash\ttab\nnew line"

    private val allPlugins = listOf(PluginId.Defaults, PluginId.Network, PluginId.Logs, PluginId.Files, PluginId.Push)

    // MARK: - App

    private val iOSApp = AppInfo(
        sessionId = id("6F9619FF-8B86-D011-B42D-00C04FC964FF"), appName = "Brew", bundleId = "coffee.brew.ios",
        appVersion = "2.4.0", buildNumber = "318", deviceName = "Ivan’s iPhone", deviceModel = "iPhone18,1",
        systemName = "iOS", systemVersion = "26.1", isSimulator = true, launchDate = date(),
        sandboxPath = "/Users/ivan/Library/Developer/CoreSimulator/Devices/5A1B77C2-9E2C-4F3A-8B1D-2C6E0F4A9D31" +
            "/data/Containers/Data/Application/9E2C4F3A-0B1D-4C6E-8F4A-9D315A1B77C2",
        sdkVersion = "0.5.0", protocolVersion = 3, plugins = allPlugins, icon = png,
        simulatorUdid = "5A1B77C2-9E2C-4F3A-8B1D-2C6E0F4A9D31", locale = "uk_UA", timeZone = "Europe/Kyiv",
        capabilities = listOf(AppCapability.RESPONSE_MOCKS), platform = Platform.IOS,
    )

    private val androidApp = AppInfo(
        sessionId = id("0B1D4C6E-8F4A-4D31-9E2C-5A1B77C2F4A9"), appName = "Brew", bundleId = "coffee.brew.android",
        appVersion = "2.4.0", buildNumber = "20400", deviceName = "Pixel 9 Pro", deviceModel = "sdk_gphone64_arm64",
        systemName = "Android", systemVersion = "16 (API 36)", isSimulator = true, launchDate = date(1_250),
        sandboxPath = "/data/user/0/coffee.brew.android", sdkVersion = "0.5.0", protocolVersion = 3,
        plugins = allPlugins, icon = png, locale = "en_US", timeZone = "America/New_York",
        capabilities = listOf(AppCapability.RESPONSE_MOCKS, AppCapability.PUSH_DELIVERY), platform = Platform.Android,
    )

    private val app = listOf(
        host(AppChannel, AppHostMessage.Hello(hostName = "Ivan’s MacBook Pro", protocolVersion = 3)),
        device(AppChannel, AppDeviceMessage.Hello(iOSApp), variant = "ios"),
        device(AppChannel, AppDeviceMessage.Hello(androidApp), variant = "android"),
        // Only the required fields: every optional one is left out.
        device(
            AppChannel,
            AppDeviceMessage.Hello(
                AppInfo(
                    sessionId = id("00000000-0000-4000-8000-000000000001"), appName = "", bundleId = "dev.lantern.minimal",
                    appVersion = "—", buildNumber = "—", deviceName = "Mac", deviceModel = "Mac16,1", systemName = "macOS",
                    systemVersion = "26.1.0", isSimulator = false, launchDate = date(),
                    sandboxPath = "/Users/ivan/Library/Application Support/dev.lantern.minimal",
                    sdkVersion = "0.5.0", protocolVersion = 3, plugins = emptyList(),
                ),
            ),
            variant = "minimal",
        ),
        device(
            AppChannel,
            AppDeviceMessage.Incompatible(
                Incompatibility(
                    appName = "Brew", bundleId = "coffee.brew.ios", sdkVersion = "0.4.1", appProtocolVersion = 2, hostProtocolVersion = 3,
                ),
            ),
        ),
    )

    // MARK: - Defaults

    private val nestedCart = PlistValue.Dictionary(
        mapOf(
            "items" to PlistValue.Array(
                listOf(
                    PlistValue.Dictionary(
                        mapOf(
                            "name" to PlistValue.String("Flat White"),
                            "quantity" to PlistValue.Integer(2),
                            "price" to PlistValue.Double(3.8),
                        ),
                    ),
                    PlistValue.Dictionary(
                        mapOf(
                            "name" to PlistValue.String("Croissant ü"),
                            "quantity" to PlistValue.Integer(1),
                            "price" to PlistValue.Double(2.5),
                            "extras" to PlistValue.Array(emptyList()),
                        ),
                    ),
                ),
            ),
            "updated" to PlistValue.Date(date(-5_000)),
            "coupon" to PlistValue.Dictionary(emptyMap()),
        ),
    )

    private fun set(key: String, value: PlistValue, suite: String? = null) = DefaultsHostMessage.Set(key, value, suite)

    private fun snapshot(suite: String?, availableSuites: List<String>, vararg entries: Pair<String, PlistValue>) =
        DefaultsDeviceMessage.Snapshot(
            DefaultsSnapshot(suite, entries.map { (key, value) -> DefaultsEntry(key, value) }, availableSuites),
        )

    private val androidSuites = listOf("datastore/settings", "onboarding")

    private val defaults = listOf(
        host(DefaultsChannel, DefaultsHostMessage.Fetch(suite = null), variant = "standard"),
        host(DefaultsChannel, DefaultsHostMessage.Fetch(suite = "group.coffee.brew"), variant = "suite"),
        host(DefaultsChannel, DefaultsHostMessage.Fetch(suite = "datastore/settings"), variant = "datastore"),
        host(DefaultsChannel, set("greeting", PlistValue.String(UNICODE)), variant = "string"),
        host(DefaultsChannel, set("launchCount", PlistValue.Integer(-2_147_483_648)), variant = "integer"),
        host(DefaultsChannel, set("discount", PlistValue.Double(0.15)), variant = "double"),
        host(DefaultsChannel, set("lastRatio", PlistValue.Double(Double.NaN)), variant = "nan"),
        host(DefaultsChannel, set("onboarding.done", PlistValue.Bool(true), suite = "group.coffee.brew"), variant = "bool"),
        host(DefaultsChannel, set("lastSync", PlistValue.Date(date(-86_400_000))), variant = "date"),
        host(DefaultsChannel, set("token", PlistValue.Data(allBytes)), variant = "data"),
        host(
            DefaultsChannel,
            set("recentSearches", PlistValue.Array(listOf(PlistValue.String("flat white"), PlistValue.Integer(2), PlistValue.Bool(false)))),
            variant = "array",
        ),
        host(DefaultsChannel, set("cart", nestedCart), variant = "dictionary"),
        // 2⁵³ + 1: a decoder that reads numbers through a double turns it into 2⁵³.
        host(DefaultsChannel, set("installTime", PlistValue.Long(9_007_199_254_740_993)), variant = "long"),
        host(DefaultsChannel, set("volume", PlistValue.Float(0.1f)), variant = "float"),
        host(DefaultsChannel, set("tags", PlistValue.StringSet(listOf("decaf", "oat milk", "ünïcødé"))), variant = "stringSet"),
        host(DefaultsChannel, DefaultsHostMessage.Remove(key = "theme", suite = "datastore/settings")),
        device(
            DefaultsChannel,
            snapshot(
                null,
                listOf("coffee.brew.ios.widget", "group.coffee.brew"),
                "cart" to nestedCart,
                "greeting" to PlistValue.String(UNICODE),
                "highScore" to PlistValue.Integer(Long.MAX_VALUE),
                "lastSync" to PlistValue.Date(date()),
                "maxZoom" to PlistValue.Double(Double.POSITIVE_INFINITY),
                "minZoom" to PlistValue.Double(Double.NEGATIVE_INFINITY),
                "pushToken" to PlistValue.Data(png),
                "ratio" to PlistValue.Double(Double.NaN),
                "tiny" to PlistValue.Double(Double.MIN_VALUE),
            ),
            variant = "ios",
        ),
        device(
            DefaultsChannel,
            snapshot(
                null,
                androidSuites,
                "installTime" to PlistValue.Long(1_796_377_260_000),
                "launchCount" to PlistValue.Integer(42),
                "onboardingDone" to PlistValue.Bool(true),
                "tags" to PlistValue.StringSet(listOf("decaf", "oat milk")),
                "userName" to PlistValue.String("Олена"),
                "volume" to PlistValue.Float(0.75f),
            ),
            variant = "sharedPreferences",
        ),
        device(
            DefaultsChannel,
            snapshot(
                "datastore/settings",
                androidSuites,
                "avatar" to PlistValue.Data(png),
                "exchangeRate" to PlistValue.Double(41.2375),
                "theme" to PlistValue.String("dark"),
            ),
            variant = "datastore",
        ),
        device(DefaultsChannel, snapshot("onboarding", emptyList()), variant = "empty"),
        device(
            DefaultsChannel,
            DefaultsDeviceMessage.Failure(
                key = "launchCount",
                suite = null,
                message = "“launchCount” is an Int; 9223372036854775807 doesn't fit in one.",
            ),
        ),
    )
}
