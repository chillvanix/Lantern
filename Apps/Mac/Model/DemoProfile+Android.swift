//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Brew on an Android emulator: what the Android SDK reports for the same app
/// (docs/protocol.md §10), so every tool can be tried on Android data without a device.
extension DemoProfile {
    static func android(launch: Date) -> DemoProfile {
        let package = "coffee.brew.android"
        return DemoProfile(
            info: AppInfo(
                sessionID: UUID(), appName: "Brew", bundleID: package, appVersion: "2.4.0", buildNumber: "318",
                deviceName: "Pixel 9 Pro", deviceModel: "sdk_gphone64_arm64", systemName: "Android", systemVersion: "16 (API 36)",
                isSimulator: true, launchDate: launch, sandboxPath: "/data/user/0/\(package)",
                sdkVersion: LanternService.sdkVersion, protocolVersion: LanternService.protocolVersion,
                plugins: [.defaults, .network, .logs, .files, .push], icon: DemoArt.appIcon(),
                locale: "en_US", timeZone: "Europe/Kyiv",
                capabilities: [AppCapability.responseMocks, AppCapability.pushDelivery], platform: .android
            ),
            suites: AndroidDemo.preferences(launch: launch),
            transactions: DemoContent.transactions(launch: launch, client: "Brew/2.4.0 (Android 16; Pixel 9 Pro) okhttp/5.1.0", platform: "android"),
            logs: AndroidDemo.logs(launch: launch, package: package),
            files: AndroidDemo.files(),
            notificationPermission: .granted,
            liveLog: { DemoContent.liveLog($0, subsystem: package, origin: .timber, file: "OrderTracker.kt") },
            heartbeat: { ("last_status_check_millis", .long(Int64($0.timeIntervalSince1970 * 1_000))) },
            refusal: AndroidDemo.refusal
        )
    }
}

private enum AndroidDemo {
    /// The default `SharedPreferences` file, another one, and a DataStore file.
    static func preferences(launch: Date) -> [String?: [String: PlistValue]] {
        [
            nil: [
                "onboarding_completed": .bool(true),
                "onboarding_version": .integer(3),
                "user_id": .string("usr_7f3a9c21"),
                "user_display_name": .string("Ivan"),
                "loyalty_tier": .string("gold"),
                "theme": .string("system"),
                "push_enabled": .bool(true),
                "roast_level": .integer(3),
                "milk_preference": .string("oat"),
                "volume": .float(0.75),
                "launch_count": .integer(42),
                "last_launch_millis": .long(Int64(launch.timeIntervalSince1970 * 1_000)),
                "favorite_skus": .stringSet(["CB-03", "FW-12"]),
                "ab_paywall_variant": .string("B"),
            ],
            "onboarding": [
                "seen_screens": .stringSet(["loyalty", "pickup", "welcome"]),
                "last_step": .integer(4),
            ],
            "datastore/settings": [
                "dark_mode": .bool(false),
                "refresh_interval_seconds": .long(300),
                "map_zoom": .double(14.5),
                "last_city": .string("Kyiv"),
                "avatar_thumbnail": .data(Data((0..<24).map { UInt8($0 * 7 % 256) })),
            ],
        ]
    }

    /// What the Android SDK answers with `failure` (docs/protocol.md §10.2).
    static func refusal(_ value: PlistValue, suite: String?) -> String? {
        let isDataStore = suite?.hasPrefix("datastore/") == true
        switch value {
        case .integer(let number) where Int32(exactly: number) == nil:
            return "\(number) doesn't fit in an Int. Choose Long for larger numbers."
        case .double, .data:
            return isDataStore ? nil : "SharedPreferences can't hold a \(value.kind.title.lowercased()). Use a DataStore file, or Float."
        case .date, .array, .dictionary:
            return "Android preferences can't hold a \(value.kind.title.lowercased())."
        default:
            return nil
        }
    }

    static func logs(launch: Date, package: String) -> [LogEntry] {
        let script: [(TimeInterval, LogLevel, String, String, LogEntry.Origin, String?)] = [
            (0.2, .info, "ActivityManager", "Start proc 5863:\(package)/u0a215 for next-top-activity", .logcat, nil),
            (0.4, .info, "BrewApp", "Launching Brew 2.4.0 (318)", .timber, "BrewApp.kt:31"),
            (0.5, .debug, "Koin", "Started 41 definitions in 3.2 ms", .logcat, nil),
            (0.9, .info, "FirebaseRemoteConfig", "Fetched config v187, 2 parameters changed", .logcat, nil),
            (1.5, .info, "AuthRepository", "Access token refreshed, expires in 3600 s", .timber, "AuthRepository.kt:131"),
            (2.4, .debug, "MenuRepository", "Cache miss for kyiv-podil, fetching from network", .timber, "MenuRepository.kt:52"),
            (2.8, .info, "MenuRepository", "Loaded 5 items in 2 categories", .timber, "MenuRepository.kt:67"),
            (3.0, .debug, "Coil", "Prefetching 5 thumbnails", .logcat, nil),
            (3.4, .warning, "Choreographer", "Skipped 31 frames!  The application may be doing too much work on its main thread.", .logcat, nil),
            (41.4, .error, "LoyaltyService", "GET /loyalty/rewards failed: HTTP 500 upstream_timeout", .timber, "LoyaltyService.kt:77"),
            (41.5, .warning, "LoyaltyService", "Showing cached rewards from 2 h ago", .timber, "LoyaltyService.kt:83"),
            (95.0, .info, "Checkout", "Google Pay sheet presented, total ₴1,200.00", .timber, "CheckoutViewModel.kt:144"),
            (97.2, .info, "Checkout", "Order ord_51k2m accepted, ETA 9 min", .timber, "CheckoutViewModel.kt:171"),
            (170.0, .error, "PromotionsApi", "java.net.SocketTimeoutException: timeout (attempt 3/3)", .timber, "PromotionsApi.kt:29"),
            (171.0, .fault, "SQLiteLog", "(1) duplicate column name: tier in \"ALTER TABLE rewards ADD COLUMN tier\"", .logcat, nil),
            (300.1, .info, "OrderTracker", "Status changed: accepted → brewing", .timber, "OrderTracker.kt:58"),
            (353.0, .info, "System.out", "cart: [FW-12 ×2, CR-01 ×1] total=1200", .standardOutput, nil),
            (353.1, .warning, "System.err", "W/System.err: at coffee.brew.sync.SyncWorker.doWork(SyncWorker.kt:44)", .standardOutput, nil),
        ]
        return script.map { offset, level, tag, message, origin, location in
            LogEntry(
                date: launch.addingTimeInterval(offset), level: level, subsystem: package,
                category: tag, message: message, origin: origin, location: location
            )
        }
    }

    /// `dataDir`, plus the external files directory, one of the roots only Android has.
    static func files() -> [String: DemoFile] {
        let day: TimeInterval = 86_400
        func text(_ string: String, _ age: TimeInterval) -> DemoFile { DemoFile(data: Data(string.utf8), modified: .now - age) }
        var sqlite = Data("SQLite format 3\0".utf8)
        sqlite.append(Data(repeating: 0, count: 4_080))
        let preferencesXML = """
            <?xml version='1.0' encoding='utf-8' standalone='yes' ?>
            <map>
                <boolean name="onboarding_completed" value="true" />
                <int name="launch_count" value="42" />
                <string name="theme">system</string>
            </map>

            """
        return [
            "shared_prefs/coffee.brew.android_preferences.xml": text(preferencesXML, 60),
            "shared_prefs/onboarding.xml": text("<?xml version='1.0' encoding='utf-8' standalone='yes' ?>\n<map />\n", day * 3),
            "files/datastore/settings.preferences_pb": DemoFile(data: Data([0x0A, 0x0F, 0x0A, 0x09]) + Data("dark_mode".utf8), modified: .now - 300),
            "files/receipts/ord_51k2m.json": text(#"{"orderId":"ord_51k2m","total":1200,"currency":"UAH","items":3}"#, 300),
            "files/avatar.png": DemoFile(data: DemoArt.drinkImage(), modified: .now - day * 20),
            "databases/brew.db": DemoFile(data: sqlite, modified: .now - 120),
            "databases/brew.db-wal": DemoFile(data: Data(repeating: 7, count: 32_768), modified: .now - 30),
            "cache/image_cache/flat-white.png": DemoFile(data: DemoArt.drinkImage(), modified: .now - 360),
            "cache/image_cache/cold-brew.png": DemoFile(data: DemoArt.drinkImage(hue: 0.58), modified: .now - 360),
            "code_cache": DemoFile(isDirectory: true),
            "no_backup/com.google.android.gms.appid-no-backup": text("", day * 30),
            "@external/files/exports/orders-2026-11.csv": text("order,total\nord_51k2m,1200\nord_4zq8p,170\n", day),
            "@external/cache/okhttp/journal": text("libcore.io.DiskLruCache\n1\n201105\n2\n", 400),
        ]
    }
}
