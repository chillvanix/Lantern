//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import Foundation
import LanternKit
import SQLite3

/// A fake device that speaks the real protocol: it answers host messages the way the SDK
/// would, keeps state in memory, and produces a little live traffic. Powers "Explore the
/// demo" and the `-demo` launch argument (used for screenshots).
@MainActor
final class DemoDevice {
    let info: AppInfo
    private weak var session: Session?
    private var defaults: [String: PlistValue]
    private var transactions: [HTTPTransaction]
    private var logs: [LogEntry]
    private var files: [String: DemoFile]
    private var tick = 0
    private var delivered: [DeliveredNotification] = []
    private var mocks: [MockRule] = []

    init() {
        let launch = Date.now.addingTimeInterval(-372)
        info = AppInfo(
            sessionID: UUID(), appName: "Brew", bundleID: "coffee.brew.ios", appVersion: "2.4.0", buildNumber: "318",
            deviceName: "iPhone 17 Pro", deviceModel: "iPhone18,1", systemName: "iOS", systemVersion: "26.1",
            isSimulator: true, launchDate: launch,
            sandboxPath: "~/Library/Developer/CoreSimulator/Devices/5A1B…/data/Containers/Data/Application/9E2C…",
            sdkVersion: LanternService.sdkVersion, protocolVersion: LanternService.protocolVersion,
            plugins: [.defaults, .network, .logs, .files, .database, .push], icon: DemoArt.appIcon(),
            simulatorUDID: "5A1B77C2-9E2C-4F3A-8B1D-2C6E0F4A9D31", locale: "en_US", timeZone: "America/Los_Angeles",
            capabilities: [AppCapability.responseMocks]
        )
        defaults = DemoContent.defaults(launch: launch)
        transactions = DemoContent.transactions(launch: launch)
        logs = DemoContent.logs(launch: launch)
        files = DemoContent.files()
    }

    func attach(to session: Session) {
        self.session = session
        reply(AppChannel.self, .hello(info))
        reply(DefaultsChannel.self, .snapshot(snapshot(suite: nil)))
        reply(NetworkChannel.self, .history(transactions))
        reply(LogsChannel.self, .history(logs))
        reply(FilesChannel.self, listing(""))
        reply(PushChannel.self, .status(pushStatus))
        Task { [weak self] in
            while let self, self.session != nil {
                try? await Task.sleep(for: .seconds(4))
                self.produceTraffic()
            }
        }
    }

    func receive(_ envelope: Envelope) {
        switch envelope.plugin {
        case .defaults:
            guard let message = try? envelope.hostMessage(of: DefaultsChannel.self) else { return }
            switch message {
            case .fetch(let suite): reply(DefaultsChannel.self, .snapshot(snapshot(suite: suite)))
            case .set(let key, let value, _): defaults[key] = value
            case .remove(let key, _): defaults[key] = nil
            }
            if case .fetch = message { return }
            reply(DefaultsChannel.self, .snapshot(snapshot(suite: nil)), after: .milliseconds(120))
        case .network:
            switch try? envelope.hostMessage(of: NetworkChannel.self) {
            case .clear:
                transactions = []
                reply(NetworkChannel.self, .cleared)
            case .setMocks(let rules):
                mocks = rules
            case nil:
                break
            }
        case .logs:
            logs = []
            reply(LogsChannel.self, .cleared)
        case .push:
            if case .clearDelivered? = try? envelope.hostMessage(of: PushChannel.self) { delivered = [] }
            reply(PushChannel.self, .status(pushStatus))
        case .files:
            guard let message = try? envelope.hostMessage(of: FilesChannel.self) else { return }
            switch message {
            case .list(let path):
                reply(FilesChannel.self, listing(path), after: .milliseconds(80))
            case .read(let path):
                let data = files[path]?.data ?? Data()
                reply(FilesChannel.self, .contents(FileContents(path: path, data: data, totalSize: Int64(data.count))))
            case .readChunk(let path, let offset):
                let data = files[path]?.data ?? Data()
                let start = min(Int(offset), data.count)
                let piece = data[start..<min(start + FileChunk.maximumSize, data.count)]
                reply(FilesChannel.self, .chunk(FileChunk(path: path, offset: offset, data: Data(piece), totalSize: Int64(data.count))))
            case .delete(let path):
                files = files.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
                reply(FilesChannel.self, listing(path.split(separator: "/").dropLast().joined(separator: "/")))
            }
        default:
            break
        }
    }

    // MARK: - Databases

    private var databaseFolder: URL?

    /// A folder standing in for the app's container, with real SQLite databases in it: the
    /// session reads them the way it reads a Simulator app's container.
    func databaseContainer() -> URL {
        if let databaseFolder { return databaseFolder }
        let folder = FileManager.default.temporaryDirectory.appending(path: "LanternDemo-\(info.sessionID.uuidString)", directoryHint: .isDirectory)
        databaseFolder = folder
        DemoDatabases.create(in: folder)
        return folder
    }

    // MARK: - Push

    func simulatePush(_ text: String) {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        let aps = object["aps"] as? [String: Any] ?? [:]
        let alert = aps["alert"] as? [String: Any] ?? [:]
        let compact = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
        if !alert.isEmpty || aps["alert"] is String {
            delivered.insert(DeliveredNotification(
                id: UUID().uuidString, date: .now,
                title: alert["title"] as? String ?? "", subtitle: alert["subtitle"] as? String ?? "",
                body: alert["body"] as? String ?? aps["alert"] as? String ?? "",
                categoryIdentifier: aps["category"] as? String ?? "", threadIdentifier: aps["thread-id"] as? String ?? "",
                userInfoJSON: compact, isRemote: true
            ), at: 0)
        }
        let entry = LogEntry(level: .info, subsystem: "coffee.brew.ios", category: "Push",
                             message: "Received push: \(alert["title"] as? String ?? "no alert")", origin: .lantern,
                             location: "AppDelegate.swift:48")
        logs.append(entry)
        reply(LogsChannel.self, .append([entry]), after: .milliseconds(300))
        reply(PushChannel.self, .status(pushStatus), after: .milliseconds(600))
    }

    private var pushStatus: PushStatus {
        PushStatus(authorization: .authorized, alertsEnabled: true, badgesEnabled: true, soundsEnabled: true,
                   isRegisteredForRemoteNotifications: true, delivered: delivered)
    }

    // MARK: - Live traffic

    private func produceTraffic() {
        tick += 1
        let entry = DemoContent.liveLog(tick)
        logs.append(entry)
        reply(LogsChannel.self, .append([entry]))
        if tick.isMultiple(of: 3), let databaseFolder {
            // The app places an order, so the Database tab has a live write to show.
            let tick = tick
            Task.detached(priority: .utility) { DemoDatabases.placeOrder(in: databaseFolder, number: tick) }
        }

        guard tick.isMultiple(of: 2) else { return }
        var request = DemoContent.liveRequest(tick)
        reply(NetworkChannel.self, .update([request]))
        Task {
            try? await Task.sleep(for: .milliseconds(Int.random(in: 180...900)))
            request.state = .completed
            request.duration = Date.now.timeIntervalSince(request.startDate)
            if let rule = mocks.firstMatch(method: request.method, url: request.url) {
                // As the SDK would: the rule answers instead of the courier service.
                request.mockRuleID = rule.id
                request.statusCode = rule.statusCode
                request.responseHeaders = rule.headers
                request.responseBody = rule.body.isEmpty ? nil : HTTPBody(
                    data: rule.body, totalSize: rule.body.count, contentType: rule.headers[name: "Content-Type"]
                )
            } else {
                request.statusCode = 200
                request.responseHeaders = [HTTPHeader(name: "Content-Type", value: "application/json")]
                request.responseBody = .json(#"{"ok":true,"position":{"lat":50.4501,"lng":30.5234},"etaMinutes":\#(9 - tick % 7)}"#)
            }
            transactions.append(request)
            reply(NetworkChannel.self, .update([request]))
        }
        if tick.isMultiple(of: 6) {
            defaults["order.lastStatusCheck"] = .date(.now)
            reply(DefaultsChannel.self, .snapshot(snapshot(suite: nil)))
        }
    }

    // MARK: - Helpers

    private func reply<C: Channel>(_ channel: C.Type, _ message: C.DeviceMessage, after delay: Duration? = nil) {
        guard let envelope = try? Envelope(channel, device: message) else { return }
        guard let delay else {
            session?.receive(envelope)
            return
        }
        Task {
            try? await Task.sleep(for: delay)
            session?.receive(envelope)
        }
    }

    private func snapshot(suite: String?) -> DefaultsSnapshot {
        let suites = ["group.coffee.brew.shared"]
        guard suite == nil else {
            return DefaultsSnapshot(suite: suite, entries: [
                DefaultsEntry(key: "widget.favoriteDrink", value: .string("Flat White")),
                DefaultsEntry(key: "widget.lastRefresh", value: .date(.now.addingTimeInterval(-90))),
            ], availableSuites: suites)
        }
        let entries = defaults.map { DefaultsEntry(key: $0.key, value: $0.value) }.sorted { $0.key < $1.key }
        return DefaultsSnapshot(suite: nil, entries: entries, availableSuites: suites)
    }

    private func listing(_ path: String) -> FilesChannel.DeviceMessage {
        let prefix = path.isEmpty ? "" : path + "/"
        var children: [String: FileItem] = [:]
        for (filePath, file) in files where filePath.hasPrefix(prefix) {
            let rest = filePath.dropFirst(prefix.count)
            guard let name = rest.split(separator: "/").first.map(String.init) else { continue }
            let childPath = prefix + name
            let isDirectory = rest.contains("/") || file.isDirectory
            let count = isDirectory ? Set(files.keys.filter { $0.hasPrefix(childPath + "/") }
                .compactMap { $0.dropFirst(childPath.count + 1).split(separator: "/").first }).count : nil
            children[name] = FileItem(
                name: name, path: childPath, isDirectory: isDirectory,
                size: isDirectory ? 0 : Int64(file.data.count), modified: file.modified, childCount: count
            )
        }
        let items = children.values.sorted {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return .listing(DirectoryListing(path: path, items: items))
    }
}

struct DemoFile {
    var data = Data()
    var modified: Date = .now
    var isDirectory = false
}

extension HTTPBody {
    static func json(_ string: String) -> HTTPBody {
        let data = Data(string.utf8)
        return HTTPBody(data: data, totalSize: data.count, contentType: "application/json")
    }
}

// MARK: - Content

private enum DemoContent {
    static func defaults(launch: Date) -> [String: PlistValue] {
        [
            "onboarding.completed": .bool(true),
            "onboarding.version": .integer(3),
            "user.id": .string("usr_7f3a9c21"),
            "user.displayName": .string("Ivan"),
            "user.loyaltyTier": .string("gold"),
            "settings.theme": .string("system"),
            "settings.pushNotifications": .bool(true),
            "settings.roastLevel": .integer(3),
            "settings.milkPreference": .string("oat"),
            "settings.volume": .double(0.75),
            "app.launchCount": .integer(42),
            "app.lastLaunch": .date(launch),
            "ab.paywallVariant": .string("B"),
            "featureFlags": .dictionary([
                "newCheckout": .bool(true),
                "loyaltyV2": .bool(false),
                "applePayExpress": .bool(true),
                "menuRefreshSeconds": .integer(300),
            ]),
            "cart.items": .array([
                .dictionary(["sku": .string("FW-12"), "name": .string("Flat White"), "quantity": .integer(2), "price": .double(4.2)]),
                .dictionary(["sku": .string("CR-01"), "name": .string("Almond Croissant"), "quantity": .integer(1), "price": .double(3.6)]),
            ]),
            "auth.refreshTokenFingerprint": .data(Data((0..<32).map { _ in UInt8.random(in: 0...255) })),
            // What Foundation stores for URLs saved in defaults: long values under long keys.
            "news.recentLinks": .array([
                .dictionary(["_CFURLString": .string("https://changelog.brew.coffee/2026/12/winter-menu-and-the-new-loyalty-tiers"),
                             "_CFURLStringType": .integer(15)]),
                .dictionary(["_CFURLString": .string("https://brew.coffee/stores/kyiv-podil?utm_source=app&utm_medium=banner"),
                             "_CFURLStringType": .integer(15)]),
            ]),
            "location.lastCity": .string("San Francisco"),
            "rating.lastPrompt": .date(launch.addingTimeInterval(-86_400 * 12)),
        ]
    }

    static func transactions(launch: Date) -> [HTTPTransaction] {
        let api = "https://api.brew.coffee/v2"
        var items: [HTTPTransaction] = []
        func add(
            _ method: String, _ url: String, at offset: TimeInterval, status: Int?, duration: TimeInterval?,
            request: HTTPBody? = nil, response: HTTPBody? = nil, error: String? = nil
        ) {
            items.append(HTTPTransaction(
                startDate: launch.addingTimeInterval(offset), url: url, method: method,
                requestHeaders: [
                    HTTPHeader(name: "Accept", value: "application/json"),
                    HTTPHeader(name: "Authorization", value: "Bearer eyJhbGciOiJIUzI1NiJ9.…"),
                    HTTPHeader(name: "User-Agent", value: "Brew/2.4.0 (iPhone; iOS 26.1)"),
                ] + (request.map { [HTTPHeader(name: "Content-Type", value: $0.contentType ?? "")] } ?? []),
                requestBody: request,
                state: error != nil ? .failed : (status == nil ? .pending : .completed),
                statusCode: status,
                responseHeaders: status == nil ? [] : [
                    HTTPHeader(name: "Cache-Control", value: "max-age=60"),
                    HTTPHeader(name: "Content-Type", value: response?.contentType ?? "application/json"),
                    HTTPHeader(name: "Date", value: launch.addingTimeInterval(offset).formatted(.iso8601)),
                    HTTPHeader(name: "Server", value: "envoy"),
                    HTTPHeader(name: "X-Request-Id", value: UUID().uuidString.lowercased()),
                ],
                responseBody: response, errorDescription: error, duration: duration
            ))
        }

        add("GET", "\(api)/config?platform=ios&version=2.4.0", at: 1.2, status: 200, duration: 0.142, response: .json(#"""
        {"minimumVersion":"2.1.0","features":{"newCheckout":true,"loyaltyV2":false},"supportEmail":"help@brew.coffee","maintenance":null}
        """#))
        add("POST", "\(api)/auth/refresh", at: 1.5, status: 200, duration: 0.231,
            request: .json(#"{"refreshToken":"rt_2f9c…","deviceId":"5A1B-77C2"}"#),
            response: .json(#"{"accessToken":"eyJhbGciOiJIUzI1NiJ9.…","expiresIn":3600,"tokenType":"Bearer"}"#))
        add("GET", "\(api)/users/me", at: 1.8, status: 200, duration: 0.118, response: .json(#"""
        {"id":"usr_7f3a9c21","name":"Ivan","email":"ivan@example.com","loyalty":{"tier":"gold","points":1280,"nextTierAt":2000},"favorites":["FW-12","CB-03"]}
        """#))
        add("GET", "\(api)/menu?store=kyiv-podil&lang=en", at: 2.4, status: 200, duration: 0.384, response: .json(DemoContent.menuJSON))
        add("GET", "https://cdn.brew.coffee/img/menu/flat-white@3x.png", at: 2.9, status: 200, duration: 0.212,
            response: HTTPBody(data: DemoArt.drinkImage(), totalSize: DemoArt.drinkImage().count, contentType: "image/png"))
        add("GET", "\(api)/stores/nearby?lat=50.4647&lng=30.5194&radius=2000", at: 3.4, status: 200, duration: 0.297, response: .json(#"""
        {"stores":[{"id":"kyiv-podil","name":"Brew Podil","distance":420,"open":true},{"id":"kyiv-center","name":"Brew Khreshchatyk","distance":1650,"open":true}]}
        """#))
        add("GET", "\(api)/loyalty/rewards", at: 40.2, status: 500, duration: 1.204,
            response: .json(#"{"error":{"code":"upstream_timeout","message":"Rewards service did not respond in time","traceId":"9c1f2e"}}"#))
        add("POST", "\(api)/orders", at: 96.7, status: 201, duration: 0.512,
            request: .json(#"{"storeId":"kyiv-podil","items":[{"sku":"FW-12","quantity":2,"milk":"oat"},{"sku":"CR-01","quantity":1}],"pickupAt":"asap","payment":"apple_pay"}"#),
            response: .json(#"{"orderId":"ord_51k2m","status":"accepted","total":{"amount":1200,"currency":"UAH"},"etaMinutes":9}"#))
        add("POST", "https://analytics.brew.coffee/v1/batch", at: 97.1, status: 204, duration: 0.088,
            request: .json(#"{"events":[{"name":"order_placed","props":{"value":1200,"items":3}},{"name":"screen_view","props":{"screen":"OrderStatus"}}]}"#))
        add("GET", "\(api)/promotions/active", at: 140, status: nil, duration: 30.0,
            error: "The request timed out.")
        add("GET", "\(api)/orders/ord_51k2m/status", at: 300, status: 200, duration: 0.074,
            response: .json(#"{"orderId":"ord_51k2m","status":"brewing","barista":"Olena","etaMinutes":6}"#))
        add("DELETE", "\(api)/cart/items/CB-03", at: 330, status: 204, duration: 0.101)
        add("POST", "https://graph.brew.coffee/graphql", at: 351, status: 200, duration: 0.138,
            request: .json(#"{"operationName":"LoyaltyCard","query":"query LoyaltyCard { me { loyalty { points tier } } }","variables":{}}"#),
            response: .json(#"{"data":{"me":{"loyalty":{"points":1280,"tier":"GOLD"}}}}"#))
        add("POST", "https://graph.brew.coffee/graphql", at: 351.4, status: 200, duration: 0.211,
            request: .json(#"{"query":"mutation AddFavorite($sku: ID!) { addFavorite(sku: $sku) { ok } }","variables":{"sku":"CB-03"}}"#),
            response: .json(#"{"data":{"addFavorite":{"ok":true}}}"#))
        add("PATCH", "\(api)/users/me/preferences", at: 352, status: 200, duration: 0.163,
            request: .json(#"{"milk":"oat","notifications":{"orderReady":true,"promotions":false}}"#),
            response: .json(#"{"updated":["milk","notifications"]}"#))
        add("GET", "\(api)/menu/seasonal", at: 371, status: nil, duration: nil)
        return items
    }

    static let menuJSON = #"""
    {"store":"kyiv-podil","currency":"UAH","categories":[{"id":"espresso","title":"Espresso","items":[{"sku":"ES-01","name":"Espresso","price":55,"caffeine":true},{"sku":"FW-12","name":"Flat White","price":85,"caffeine":true,"milk":["whole","oat","almond"]},{"sku":"CB-03","name":"Cold Brew","price":90,"caffeine":true,"seasonal":false}]},{"id":"bakery","title":"Bakery","items":[{"sku":"CR-01","name":"Almond Croissant","price":75,"vegan":false},{"sku":"BN-02","name":"Banana Bread","price":65,"vegan":true}]}],"updatedAt":"2026-11-28T08:00:00Z"}
    """#

    static func logs(launch: Date) -> [LogEntry] {
        let bundle = "coffee.brew.ios"
        let script: [(TimeInterval, LogLevel, String, String, LogEntry.Origin, String?)] = [
            (0.4, .info, "App", "Launching Brew 2.4.0 (318)", .lantern, "BrewApp.swift:24"),
            (0.5, .debug, "DI", "Container ready: 41 registrations in 3.2 ms", .lantern, "Container.swift:88"),
            (0.9, .notice, "Remote Config", "Fetched config v187, 2 feature flags changed", .osLog, nil),
            (1.5, .info, "Auth", "Access token refreshed, expires in 3600 s", .lantern, "AuthService.swift:131"),
            (2.4, .debug, "Menu", "Cache miss for kyiv-podil, fetching from network", .lantern, "MenuRepository.swift:52"),
            (2.8, .info, "Menu", "Loaded 5 items in 2 categories", .lantern, "MenuRepository.swift:67"),
            (3.0, .debug, "Images", "Prefetching 5 thumbnails (concurrency 4)", .osLog, nil),
            (3.5, .info, "Location", "Nearest store: Brew Podil (420 m)", .lantern, "StoreLocator.swift:40"),
            (12.0, .debug, "Analytics", "Queued screen_view(Menu)", .osLog, nil),
            (41.4, .error, "Loyalty", "GET /loyalty/rewards failed: HTTP 500 upstream_timeout", .lantern, "LoyaltyService.swift:77"),
            (41.5, .warning, "Loyalty", "Showing cached rewards from 2 h ago", .lantern, "LoyaltyService.swift:83"),
            (95.0, .info, "Checkout", "Apple Pay sheet presented, total ₴1,200.00", .lantern, "CheckoutViewModel.swift:144"),
            (97.2, .notice, "Checkout", "Order ord_51k2m accepted, ETA 9 min", .lantern, "CheckoutViewModel.swift:171"),
            (97.3, .info, "Push", "Scheduled local notification order-ready (+540 s)", .osLog, nil),
            (170.0, .error, "Promotions", "Request timed out after 30.0 s (attempt 3/3)", .lantern, "PromotionsAPI.swift:29"),
            (171.0, .fault, "Database", "Migration v14 → v15 skipped: column 'tier' already exists", .osLog, nil),
            (300.1, .info, "Orders", "Status changed: accepted → brewing", .lantern, "OrderTracker.swift:58"),
            (352.2, .debug, "Settings", "Preferences synced (milk, notifications)", .lantern, "SettingsStore.swift:36"),
            (353.0, .info, "print", "🛒 cart: [FW-12 ×2, CR-01 ×1] total=1200", .standardOutput, nil),
            (353.1, .info, "stderr", "2026-11-28T15:20:01+0200 info Brew.Sync : synced 3 records [swift-log]", .standardOutput, nil),
        ]
        return script.map { offset, level, category, message, origin, location in
            LogEntry(
                date: launch.addingTimeInterval(offset), level: level,
                subsystem: origin == .osLog ? "\(bundle).\(category.lowercased().replacingOccurrences(of: " ", with: "-"))" : bundle,
                category: category, message: message, origin: origin, location: location
            )
        }
    }

    static func liveLog(_ tick: Int) -> LogEntry {
        let messages: [(LogLevel, String, String)] = [
            (.debug, "Orders", "Polling order status (every 8 s)"),
            (.info, "Location", "Courier position updated"),
            (.debug, "Analytics", "Flushed 3 events"),
            (.info, "Orders", "ETA recalculated"),
            (.warning, "Network", "Slow response: 912 ms for /orders/ord_51k2m/status"),
        ]
        let (level, category, message) = messages[tick % messages.count]
        return LogEntry(level: level, subsystem: "coffee.brew.ios", category: category, message: message, origin: .lantern,
                        location: "OrderTracker.swift:\(60 + tick % 9)")
    }

    static func liveRequest(_ tick: Int) -> HTTPTransaction {
        HTTPTransaction(
            url: "https://api.brew.coffee/v2/orders/ord_51k2m/status", method: "GET",
            requestHeaders: [HTTPHeader(name: "Accept", value: "application/json")]
        )
    }

    static func files() -> [String: DemoFile] {
        let day: TimeInterval = 86_400
        func text(_ string: String, _ age: TimeInterval) -> DemoFile { DemoFile(data: Data(string.utf8), modified: .now - age) }
        let plist = (try? PropertyListSerialization.data(
            fromPropertyList: ["onboarding.completed": true, "app.launchCount": 42, "settings.theme": "system"],
            format: .binary, options: 0
        )) ?? Data()
        var sqlite = Data("SQLite format 3\0".utf8)
        sqlite.append(Data(repeating: 0, count: 4080))
        return [
            "Documents/receipts/ord_51k2m.json": text(#"{"orderId":"ord_51k2m","total":1200,"currency":"UAH","items":3}"#, 300),
            "Documents/receipts/ord_4zq8p.json": text(#"{"orderId":"ord_4zq8p","total":170,"currency":"UAH","items":2}"#, day * 3),
            "Documents/avatar.png": DemoFile(data: DemoArt.drinkImage(), modified: .now - day * 20),
            "@group.coffee.brew.shared/Library/Preferences/group.coffee.brew.shared.plist": DemoFile(data: plist, modified: .now - 90),
            "@group.coffee.brew.shared/widget/next-order.json": text(#"{"orderId":"ord_51k2m","eta":"09:41","drink":"Flat White"}"#, 300),
            "@group.coffee.brew.shared/widget/thumbnail.png": DemoFile(data: DemoArt.drinkImage(hue: 0.58), modified: .now - 300),
            "Documents/notes.txt": text("Remember: Olena makes the best flat white on Tuesdays.\n", day * 2),
            "Library/Preferences/coffee.brew.ios.plist": DemoFile(data: plist, modified: .now - 60),
            "Library/Application Support/Brew.sqlite": DemoFile(data: sqlite, modified: .now - 120),
            "Library/Application Support/Brew.sqlite-wal": DemoFile(data: Data(repeating: 7, count: 32_768), modified: .now - 30),
            "Library/Caches/menu/kyiv-podil.json": text(DemoContent.menuJSON, 360),
            "Library/Caches/images/flat-white@3x.png": DemoFile(data: DemoArt.drinkImage(), modified: .now - 360),
            "Library/Caches/images/cold-brew@3x.png": DemoFile(data: DemoArt.drinkImage(hue: 0.58), modified: .now - 360),
            "Library/Caches/images/croissant@3x.png": DemoFile(data: DemoArt.drinkImage(hue: 0.11), modified: .now - 359),
            "tmp/upload-7F3A.part": DemoFile(data: Data(repeating: 1, count: 128_000), modified: .now - 10),
            "SystemData": DemoFile(isDirectory: true),
        ]
    }
}

/// Generated artwork so the demo needs no bundled assets.
/// Brew's demo databases: a SwiftData store (Core Data's tables, Z-prefixed) and a plain
/// SQLite file, like the Brew demo app keeps.
private enum DemoDatabases {
    static func create(in folder: URL) {
        let support = folder.appending(path: "Library/Application Support")
        let documents = folder.appending(path: "Documents")
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let reference = Date(timeIntervalSinceReferenceDate: 0)
        let now = Date.now.timeIntervalSince(reference)
        let drinks = [("Flat White", 4.8), ("Oat Latte", 5.2), ("Cold Brew", 4.9), ("Cortado", 4.6), ("Mocha", 5.4), ("Espresso", 3.2)]
        var orders: [String] = []
        for index in 0..<48 {
            let drink = drinks[index % drinks.count]
            let size = index % 3 + 1
            let placed = now - Double(index) * 2_700 - Double(index * index % 600)
            let note = index % 7 == 0 ? "'extra hot ☕'" : "NULL"
            orders.append("(\(index + 1), 2, 1, '\(drink.0)', \(size), \(String(format: "%.2f", drink.1 + Double(size - 1) * 0.4)), \(placed.rounded()), \(note), \(index % 5 == 0 ? 0 : 1))")
        }
        run(at: support.appending(path: "default.store"), """
            PRAGMA journal_mode = WAL;
            CREATE TABLE ZORDER (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZDRINKNAME VARCHAR, ZSIZE INTEGER,
                ZPRICE FLOAT, ZPLACEDAT TIMESTAMP, ZNOTE VARCHAR, ZISPAID INTEGER);
            CREATE TABLE ZCUSTOMER (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZNAME VARCHAR, ZSTAMPS INTEGER, ZAVATAR BLOB);
            CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
            CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR(255), Z_PLIST BLOB);
            CREATE INDEX ZORDER_ZPLACEDAT_INDEX ON ZORDER (ZPLACEDAT);
            INSERT INTO ZORDER VALUES \(orders.joined(separator: ", "));
            INSERT INTO ZCUSTOMER VALUES (1, 1, 1, 'Ivan', 7, x'89504E470D0A1A0A'), (2, 1, 1, 'Olena', 12, NULL), (3, 1, 1, 'Marta', 3, NULL);
            INSERT INTO Z_PRIMARYKEY VALUES (1, 'Customer', 0, 3), (2, 'Order', 0, 48);
            INSERT INTO Z_METADATA VALUES (1, '9E2C4F3A-0B1D-4C6E-8F4A-9D315A1B77C2', x'62706C6973743030');
            """)
        run(at: documents.appending(path: "brew.sqlite"), """
            CREATE TABLE drinks (id INTEGER PRIMARY KEY, name TEXT NOT NULL, price REAL NOT NULL, caffeine_mg INTEGER);
            CREATE TABLE loyalty_events (id INTEGER PRIMARY KEY AUTOINCREMENT, customer TEXT, kind TEXT, at TEXT DEFAULT CURRENT_TIMESTAMP);
            CREATE VIEW strong_drinks AS SELECT name, caffeine_mg FROM drinks WHERE caffeine_mg >= 120;
            INSERT INTO drinks (name, price, caffeine_mg) VALUES ('Flat White', 4.8, 130), ('Oat Latte', 5.2, 75), ('Cold Brew', 4.9, 200),
                ('Cortado', 4.6, 130), ('Mocha', 5.4, 95), ('Espresso', 3.2, 65), ('Chai Latte', 4.7, NULL);
            INSERT INTO loyalty_events (customer, kind) VALUES ('Ivan', 'stamp'), ('Ivan', 'stamp'), ('Olena', 'reward'), ('Marta', 'stamp');
            """)
    }

    /// A write, as the app makes one; off the main thread like a real app's would be.
    nonisolated static func placeOrder(in folder: URL, number: Int) {
        let drinks = ["Flat White", "Oat Latte", "Cold Brew", "Cortado", "Mocha"]
        let placed = Date.now.timeIntervalSinceReferenceDate.rounded()
        var handle: OpaquePointer?
        guard sqlite3_open(folder.appending(path: "Library/Application Support/default.store").path, &handle) == SQLITE_OK else { return }
        sqlite3_exec(handle, """
            INSERT INTO ZORDER (Z_ENT, Z_OPT, ZDRINKNAME, ZSIZE, ZPRICE, ZPLACEDAT, ZNOTE, ZISPAID)
            VALUES (2, 1, '\(drinks[number % drinks.count])', 2, 5.2, \(placed), NULL, 0);
            UPDATE Z_PRIMARYKEY SET Z_MAX = Z_MAX + 1 WHERE Z_ENT = 2;
            """, nil, nil, nil)
        sqlite3_close(handle)
    }

    private static func run(at url: URL, _ sql: String) {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else { return }
        sqlite3_exec(handle, sql, nil, nil, nil)
        sqlite3_close(handle)
    }
}

private enum DemoArt {
    static func appIcon() -> Data? {
        render(size: 256) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: 56, yRadius: 56)
            NSGradient(colors: [NSColor(red: 0.42, green: 0.25, blue: 0.16, alpha: 1), NSColor(red: 0.2, green: 0.11, blue: 0.07, alpha: 1)])?
                .draw(in: path, angle: -90)
            let cup = NSBezierPath(roundedRect: NSRect(x: 72, y: 70, width: 96, height: 92), xRadius: 18, yRadius: 18)
            NSColor(white: 0.97, alpha: 1).setFill()
            cup.fill()
            let handle = NSBezierPath(ovalIn: NSRect(x: 150, y: 96, width: 46, height: 46))
            handle.lineWidth = 12
            NSColor(white: 0.97, alpha: 1).setStroke()
            handle.stroke()
            NSColor(red: 0.42, green: 0.25, blue: 0.16, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 84, y: 142, width: 72, height: 14)).fill()
        }
    }

    static func drinkImage(hue: CGFloat = 0.07) -> Data {
        render(size: 360) { rect in
            NSGradient(colors: [
                NSColor(hue: hue, saturation: 0.35, brightness: 0.95, alpha: 1),
                NSColor(hue: hue, saturation: 0.65, brightness: 0.55, alpha: 1),
            ])?.draw(in: rect, angle: -60)
            NSColor(white: 1, alpha: 0.92).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 80, dy: 80)).fill()
            NSColor(hue: hue, saturation: 0.55, brightness: 0.45, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 104, dy: 104)).fill()
            NSColor(white: 1, alpha: 0.85).setFill()
            let heart = NSBezierPath()
            heart.move(to: NSPoint(x: 180, y: 140))
            heart.curve(to: NSPoint(x: 180, y: 205), controlPoint1: NSPoint(x: 120, y: 175), controlPoint2: NSPoint(x: 150, y: 230))
            heart.curve(to: NSPoint(x: 180, y: 140), controlPoint1: NSPoint(x: 210, y: 230), controlPoint2: NSPoint(x: 240, y: 175))
            heart.fill()
        } ?? Data()
    }

    private static func render(size: Int, draw: (NSRect) -> Void) -> Data? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        draw(NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
