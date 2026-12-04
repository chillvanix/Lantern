//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Every protocol message variant with realistic values, plus the edge cases another
/// implementation is most likely to get wrong: non-ASCII text, NaN and ±Infinity,
/// integers past 2⁵³, nested values, binary data, omitted optionals and empty lists.
///
/// The fixtures in Tests/Fixtures/protocol are recorded from these. Adding a message case
/// means adding a sample here and its name to `ProtocolFixtureTests.expectedCases`.
enum ProtocolSamples {
    static let all: [ProtocolSample] = app + defaults + network + logs + files + push

    /// Samples that also get a framed binary fixture: one per plugin, the larger the better.
    static let framed: Set<String> = [
        "app.host.hello",
        "app.device.hello.android",
        "defaults.device.snapshot.ios",
        "network.device.history",
        "logs.device.append",
        "files.device.chunk",
        "push.host.deliver",
    ]

    /// Frames a receiver must refuse, and then close the connection.
    static let invalidFrames: [InvalidFrame] = [
        InvalidFrame(name: "zero-length", bytes: [0, 0, 0, 0], maximum: WireFrame.maximumLength, error: .malformed),
        InvalidFrame(
            name: "over-frame-limit", bytes: [0x04, 0, 0, 0x01],
            maximum: WireFrame.maximumLength, error: .tooLarge(WireFrame.maximumLength + 1)
        ),
        InvalidFrame(
            name: "over-host-message-limit", bytes: [0, 0x10, 0, 0x01],
            maximum: WireFrame.maximumHostMessageLength, error: .tooLarge(WireFrame.maximumHostMessageLength + 1)
        ),
        // Says the plugin id has 5 bytes; the payload has room for 2.
        InvalidFrame(name: "id-overruns-payload", bytes: [0, 0, 0, 3, 5, 0x61, 0x70], maximum: WireFrame.maximumLength, error: .malformed),
        InvalidFrame(name: "id-not-utf8", bytes: [0, 0, 0, 3, 2, 0xFF, 0xFE], maximum: WireFrame.maximumLength, error: .malformed),
    ]

    // MARK: - Shared values

    /// 2026-12-04 09:41:00 UTC, plus `milliseconds`. Whole milliseconds, as on the wire.
    static func date(_ milliseconds: Int64 = 0) -> Date {
        Date(timeIntervalSince1970: Double(1_796_377_260_000 + milliseconds) / 1_000)
    }

    static func id(_ text: String) -> UUID { UUID(uuidString: text)! }

    /// A real 1×1 PNG: binary bytes that are not UTF-8.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

    /// Every byte value once: what base64 must carry unchanged.
    static let allBytes = Data((0...255).map(UInt8.init))

    /// Text that breaks naive encoders: Cyrillic, an emoji with a skin-tone modifier,
    /// right-to-left Arabic, CJK, quotes, a backslash, a slash, a tab and a newline.
    static let unicode = "Привіт 👋🏽 مرحبا 你好 — \"quoted\" \\ back/slash\ttab\nnew line"

    // MARK: - App

    static let iOSApp = AppInfo(
        sessionID: id("6F9619FF-8B86-D011-B42D-00C04FC964FF"), appName: "Brew", bundleID: "coffee.brew.ios",
        appVersion: "2.4.0", buildNumber: "318", deviceName: "Ivan’s iPhone", deviceModel: "iPhone18,1",
        systemName: "iOS", systemVersion: "26.1", isSimulator: true, launchDate: date(),
        sandboxPath: "/Users/ivan/Library/Developer/CoreSimulator/Devices/5A1B77C2-9E2C-4F3A-8B1D-2C6E0F4A9D31"
            + "/data/Containers/Data/Application/9E2C4F3A-0B1D-4C6E-8F4A-9D315A1B77C2",
        sdkVersion: "0.5.0", protocolVersion: 3, plugins: [.defaults, .network, .logs, .files, .push], icon: png,
        simulatorUDID: "5A1B77C2-9E2C-4F3A-8B1D-2C6E0F4A9D31", locale: "uk_UA", timeZone: "Europe/Kyiv",
        isInjected: nil, capabilities: [AppCapability.responseMocks], platform: .iOS
    )

    static let androidApp = AppInfo(
        sessionID: id("0B1D4C6E-8F4A-4D31-9E2C-5A1B77C2F4A9"), appName: "Brew", bundleID: "coffee.brew.android",
        appVersion: "2.4.0", buildNumber: "20400", deviceName: "Pixel 9 Pro", deviceModel: "sdk_gphone64_arm64",
        systemName: "Android", systemVersion: "16 (API 36)", isSimulator: true, launchDate: date(1_250),
        sandboxPath: "/data/user/0/coffee.brew.android", sdkVersion: "0.5.0", protocolVersion: 3,
        plugins: [.defaults, .network, .logs, .files, .push], icon: png, locale: "en_US", timeZone: "America/New_York",
        capabilities: [AppCapability.responseMocks, AppCapability.pushDelivery], platform: .android
    )

    static let app: [ProtocolSample] = [
        .host(AppChannel.self, .hello(hostName: "Ivan’s MacBook Pro", protocolVersion: 3)),
        .device(AppChannel.self, .hello(iOSApp), variant: "ios"),
        .device(AppChannel.self, .hello(androidApp), variant: "android"),
        // Only the required fields: every optional one is left out, as Swift encodes `nil`.
        .device(AppChannel.self, .hello(AppInfo(
            sessionID: id("00000000-0000-4000-8000-000000000001"), appName: "", bundleID: "dev.lantern.minimal",
            appVersion: "—", buildNumber: "—", deviceName: "Mac", deviceModel: "Mac16,1", systemName: "macOS",
            systemVersion: "26.1.0", isSimulator: false, launchDate: date(), sandboxPath: "/Users/ivan/Library/Application Support/dev.lantern.minimal",
            sdkVersion: "0.5.0", protocolVersion: 3, plugins: [], icon: nil
        )), variant: "minimal"),
        .device(AppChannel.self, .incompatible(Incompatibility(
            appName: "Brew", bundleID: "coffee.brew.ios", sdkVersion: "0.4.1", appProtocolVersion: 2, hostProtocolVersion: 3
        ))),
    ]

    // MARK: - Defaults

    static let defaults: [ProtocolSample] = [
        .host(DefaultsChannel.self, .fetch(suite: nil), variant: "standard"),
        .host(DefaultsChannel.self, .fetch(suite: "group.coffee.brew"), variant: "suite"),
        .host(DefaultsChannel.self, .fetch(suite: "datastore/settings"), variant: "datastore"),
        .host(DefaultsChannel.self, .set(key: "greeting", value: .string(unicode), suite: nil), variant: "string"),
        .host(DefaultsChannel.self, .set(key: "launchCount", value: .integer(-2_147_483_648), suite: nil), variant: "integer"),
        .host(DefaultsChannel.self, .set(key: "discount", value: .double(0.15), suite: nil), variant: "double"),
        .host(DefaultsChannel.self, .set(key: "lastRatio", value: .double(.nan), suite: nil), variant: "nan"),
        .host(DefaultsChannel.self, .set(key: "onboarding.done", value: .bool(true), suite: "group.coffee.brew"), variant: "bool"),
        .host(DefaultsChannel.self, .set(key: "lastSync", value: .date(date(-86_400_000)), suite: nil), variant: "date"),
        .host(DefaultsChannel.self, .set(key: "token", value: .data(allBytes), suite: nil), variant: "data"),
        .host(DefaultsChannel.self, .set(key: "recentSearches", value: .array([.string("flat white"), .integer(2), .bool(false)]), suite: nil),
              variant: "array"),
        .host(DefaultsChannel.self, .set(key: "cart", value: nestedCart, suite: nil), variant: "dictionary"),
        // 2⁵³ + 1: a decoder that reads numbers through a double turns it into 2⁵³.
        .host(DefaultsChannel.self, .set(key: "installTime", value: .long(9_007_199_254_740_993), suite: nil), variant: "long"),
        .host(DefaultsChannel.self, .set(key: "volume", value: .float(0.1), suite: nil), variant: "float"),
        .host(DefaultsChannel.self, .set(key: "tags", value: .stringSet(["decaf", "oat milk", "ünïcødé"]), suite: nil), variant: "stringSet"),
        .host(DefaultsChannel.self, .remove(key: "theme", suite: "datastore/settings")),
        .device(DefaultsChannel.self, .snapshot(DefaultsSnapshot(
            suite: nil,
            entries: [
                DefaultsEntry(key: "cart", value: nestedCart),
                DefaultsEntry(key: "greeting", value: .string(unicode)),
                DefaultsEntry(key: "highScore", value: .integer(Int.max)),
                DefaultsEntry(key: "lastSync", value: .date(date())),
                DefaultsEntry(key: "maxZoom", value: .double(.infinity)),
                DefaultsEntry(key: "minZoom", value: .double(-.infinity)),
                DefaultsEntry(key: "pushToken", value: .data(png)),
                DefaultsEntry(key: "ratio", value: .double(.nan)),
                DefaultsEntry(key: "tiny", value: .double(5e-324)),
            ],
            availableSuites: ["coffee.brew.ios.widget", "group.coffee.brew"]
        )), variant: "ios"),
        .device(DefaultsChannel.self, .snapshot(DefaultsSnapshot(
            suite: nil,
            entries: [
                DefaultsEntry(key: "installTime", value: .long(1_796_377_260_000)),
                DefaultsEntry(key: "launchCount", value: .integer(42)),
                DefaultsEntry(key: "onboardingDone", value: .bool(true)),
                DefaultsEntry(key: "tags", value: .stringSet(["decaf", "oat milk"])),
                DefaultsEntry(key: "userName", value: .string("Олена")),
                DefaultsEntry(key: "volume", value: .float(0.75)),
            ],
            availableSuites: ["datastore/settings", "onboarding"]
        )), variant: "sharedPreferences"),
        .device(DefaultsChannel.self, .snapshot(DefaultsSnapshot(
            suite: "datastore/settings",
            entries: [
                DefaultsEntry(key: "avatar", value: .data(png)),
                DefaultsEntry(key: "exchangeRate", value: .double(41.237_5)),
                DefaultsEntry(key: "theme", value: .string("dark")),
            ],
            availableSuites: ["datastore/settings", "onboarding"]
        )), variant: "datastore"),
        .device(DefaultsChannel.self, .snapshot(DefaultsSnapshot(suite: "onboarding", entries: [], availableSuites: [])), variant: "empty"),
        .device(DefaultsChannel.self, .failure(
            key: "launchCount", suite: nil, message: "“launchCount” is an Int; 9223372036854775807 doesn't fit in one."
        )),
    ]

    static let nestedCart = PlistValue.dictionary([
        "items": .array([
            .dictionary(["name": .string("Flat White"), "quantity": .integer(2), "price": .double(3.8)]),
            .dictionary(["name": .string("Croissant ü"), "quantity": .integer(1), "price": .double(2.5), "extras": .array([])]),
        ]),
        "updated": .date(date(-5_000)),
        "coupon": .dictionary([:]),
    ])
}
