//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import Foundation
import LanternKit

/// A fake device that speaks the real protocol: it answers host messages the way the SDK
/// would, keeps state in memory, and produces a little live traffic. Powers "Explore the
/// demo" and the `-demo` launch argument (used for screenshots). Its content and its
/// platform's rules come from a ``DemoProfile``: Brew on an iPhone Simulator, or Brew on
/// an Android emulator.
@MainActor
final class DemoDevice {
    let info: AppInfo
    private let profile: DemoProfile
    private weak var session: Session?
    /// Preferences by suite; `nil` is the standard one.
    private var suites: [String?: [String: PlistValue]]
    private var transactions: [HTTPTransaction]
    private var logs: [LogEntry]
    private var files: [String: DemoFile]
    private var tick = 0
    private var delivered: [DeliveredNotification] = []
    private var mocks: [MockRule] = []

    init(platform: Platform = .iOS) {
        let launch = Date.now.addingTimeInterval(-372)
        profile = platform == .android ? .android(launch: launch) : .iOS(launch: launch)
        info = profile.info
        suites = profile.suites
        transactions = profile.transactions
        logs = profile.logs
        files = profile.files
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
            case .fetch(let suite):
                reply(DefaultsChannel.self, .snapshot(snapshot(suite: suite)))
            case .set(let key, let value, let suite):
                // As the Android SDK would: a value the store can't hold changes nothing.
                if let refusal = profile.refusal(value, suite) {
                    reply(DefaultsChannel.self, .failure(key: key, suite: suite, message: refusal))
                    return
                }
                suites[suite, default: [:]][key] = value
                reply(DefaultsChannel.self, .snapshot(snapshot(suite: suite)), after: .milliseconds(120))
            case .remove(let key, let suite):
                suites[suite]?[key] = nil
                reply(DefaultsChannel.self, .snapshot(snapshot(suite: suite)), after: .milliseconds(120))
            }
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
            switch try? envelope.hostMessage(of: PushChannel.self) {
            case .deliver(let delivery)?:
                deliver(delivery)
            case .clearDelivered?:
                delivered = []
                reply(PushChannel.self, .status(pushStatus))
            case .refresh?, nil:
                reply(PushChannel.self, .status(pushStatus))
            }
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
        let entry = LogEntry(level: .info, subsystem: info.bundleID, category: "Push",
                             message: "Received push: \(alert["title"] as? String ?? "no alert")", origin: .lantern,
                             location: "AppDelegate.swift:48")
        logs.append(entry)
        reply(LogsChannel.self, .append([entry]), after: .milliseconds(300))
        reply(PushChannel.self, .status(pushStatus), after: .milliseconds(600))
    }

    /// `push.deliver`, as the Android SDK answers it when the app has no Firebase: the
    /// message becomes a notification Lantern posts for the app (docs/protocol.md §10.5).
    private func deliver(_ delivery: PushDelivery) {
        guard info.capabilities?.contains(AppCapability.pushDelivery) == true else {
            reply(PushChannel.self, .delivery(PushDeliveryResult(id: delivery.id, outcome: .failed(reason: "This app doesn't deliver pushes itself."))))
            return
        }
        let message = (try? JSONSerialization.jsonObject(with: Data(delivery.payloadJSON.utf8))) as? [String: Any] ?? [:]
        let notification = message["notification"] as? [String: Any] ?? [:]
        let android = (message["android"] as? [String: Any])?["notification"] as? [String: Any] ?? [:]
        let data = message["data"] as? [String: String] ?? [:]
        let tag = android["tag"] as? String
        let notificationID = "\(tag ?? "lantern"):\(delivered.count + 1)"
        if let tag { delivered.removeAll { $0.id.hasPrefix(tag + ":") } }
        let userInfo = (try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
        delivered.insert(DeliveredNotification(
            id: notificationID, date: .now,
            title: notification["title"] as? String ?? "", subtitle: "", body: notification["body"] as? String ?? "",
            categoryIdentifier: "", threadIdentifier: "", userInfoJSON: userInfo, isRemote: true,
            channelID: android["channel_id"] as? String ?? "lantern_push"
        ), at: 0)
        reply(PushChannel.self, .delivery(PushDeliveryResult(id: delivery.id, outcome: .localNotification(notificationID: notificationID))),
              after: .milliseconds(250))
        reply(PushChannel.self, .status(pushStatus), after: .milliseconds(300))
    }

    private var pushStatus: PushStatus {
        PushStatus(authorization: .authorized, alertsEnabled: true, badgesEnabled: true, soundsEnabled: true,
                   isRegisteredForRemoteNotifications: true, delivered: delivered,
                   notificationPermission: profile.notificationPermission)
    }

    // MARK: - Live traffic

    private func produceTraffic() {
        tick += 1
        let entry = profile.liveLog(tick)
        logs.append(entry)
        reply(LogsChannel.self, .append([entry]))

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
            let heartbeat = profile.heartbeat(.now)
            suites[nil, default: [:]][heartbeat.key] = heartbeat.value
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
        let entries = (suites[suite] ?? [:]).map { DefaultsEntry(key: $0.key, value: $0.value) }.sorted { $0.key < $1.key }
        let available = suites.keys.compactMap(\.self).sorted()
        return DefaultsSnapshot(suite: suite, entries: entries, availableSuites: available)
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

/// Everything that makes a demo device an iPhone or an Android phone.
struct DemoProfile {
    let info: AppInfo
    /// Preferences by suite; `nil` is the standard one.
    let suites: [String?: [String: PlistValue]]
    let transactions: [HTTPTransaction]
    let logs: [LogEntry]
    let files: [String: DemoFile]
    let notificationPermission: NotificationPermission?
    /// One line of live logging per tick.
    let liveLog: (Int) -> LogEntry
    /// A preference the app updates every few ticks, so the Defaults tool shows a change.
    let heartbeat: (Date) -> (key: String, value: PlistValue)
    /// Why the app's store would refuse a value in a suite, or `nil` when it takes it.
    let refusal: (PlistValue, String?) -> String?

    static func iOS(launch: Date) -> DemoProfile {
        let bundleID = "coffee.brew.ios"
        return DemoProfile(
            info: AppInfo(
                sessionID: UUID(), appName: "Brew", bundleID: bundleID, appVersion: "2.4.0", buildNumber: "318",
                deviceName: "iPhone 17 Pro", deviceModel: "iPhone18,1", systemName: "iOS", systemVersion: "26.1",
                isSimulator: true, launchDate: launch,
                sandboxPath: "~/Library/Developer/CoreSimulator/Devices/5A1B…/data/Containers/Data/Application/9E2C…",
                sdkVersion: LanternService.sdkVersion, protocolVersion: LanternService.protocolVersion,
                plugins: [.defaults, .network, .logs, .files, .push], icon: DemoArt.appIcon(),
                simulatorUDID: "5A1B77C2-9E2C-4F3A-8B1D-2C6E0F4A9D31", locale: "en_US", timeZone: "America/Los_Angeles",
                capabilities: [AppCapability.responseMocks], platform: .iOS
            ),
            suites: [
                nil: DemoContent.defaults(launch: launch),
                "group.coffee.brew.shared": [
                    "widget.favoriteDrink": .string("Flat White"),
                    "widget.lastRefresh": .date(.now.addingTimeInterval(-90)),
                ],
            ],
            transactions: DemoContent.transactions(launch: launch, client: "Brew/2.4.0 (iPhone; iOS 26.1)", platform: "ios"),
            logs: DemoContent.logs(launch: launch),
            files: DemoContent.files(),
            notificationPermission: nil,
            liveLog: { DemoContent.liveLog($0, subsystem: bundleID, origin: .lantern, file: "OrderTracker.swift") },
            heartbeat: { ("order.lastStatusCheck", .date($0)) },
            refusal: { _, _ in nil }
        )
    }
}

enum DemoContent {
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
            "location.lastCity": .string("San Francisco"),
            "rating.lastPrompt": .date(launch.addingTimeInterval(-86_400 * 12)),
        ]
    }

    static func transactions(launch: Date, client: String, platform: String) -> [HTTPTransaction] {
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
                    HTTPHeader(name: "User-Agent", value: client),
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

        add("GET", "\(api)/config?platform=\(platform)&version=2.4.0", at: 1.2, status: 200, duration: 0.142, response: .json(#"""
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

    static func liveLog(_ tick: Int, subsystem: String, origin: LogEntry.Origin, file: String) -> LogEntry {
        let messages: [(LogLevel, String, String)] = [
            (.debug, "Orders", "Polling order status (every 8 s)"),
            (.info, "Location", "Courier position updated"),
            (.debug, "Analytics", "Flushed 3 events"),
            (.info, "Orders", "ETA recalculated"),
            (.warning, "Network", "Slow response: 912 ms for /orders/ord_51k2m/status"),
        ]
        let (level, category, message) = messages[tick % messages.count]
        return LogEntry(level: level, subsystem: subsystem, category: category, message: message, origin: origin,
                        location: "\(file):\(60 + tick % 9)")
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
enum DemoArt {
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
