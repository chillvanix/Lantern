//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The network, logs, files and push samples (see ``ProtocolSamples``).
extension ProtocolSamples {
    // MARK: - Network

    static let network: [ProtocolSample] = [
        .host(NetworkChannel.self, .clear),
        .host(NetworkChannel.self, .setMocks([fullMock, minimalMock])),
        .host(NetworkChannel.self, .setMocks([]), variant: "empty"),
        .device(NetworkChannel.self, .history([completedGET, binaryPOST, failedRequest, redirect, mocked, pending])),
        .device(NetworkChannel.self, .history([]), variant: "empty"),
        .device(NetworkChannel.self, .update([completedGET])),
        .device(NetworkChannel.self, .cleared),
    ]

    static let fullMock = MockRule(
        id: id("3F2504E0-4F89-11D3-9A0C-0305E82C3301"), isEnabled: true, name: "Empty cart ✨", method: "GET",
        urlPattern: "https://api.brew.coffee/v2/cart*", statusCode: 200,
        headers: [HTTPHeader(name: "Content-Type", value: "application/json; charset=utf-8")],
        body: Data(#"{"items":[],"note":"порожньо"}"#.utf8), delay: 1.5
    )

    /// Every optional left out: any method, no name, headers or body, no delay.
    static let minimalMock = MockRule(
        id: id("3F2504E0-4F89-11D3-9A0C-0305E82C3302"), isEnabled: false, urlPattern: "*/analytics/*", statusCode: 204
    )

    static let completedGET = HTTPTransaction(
        id: id("A1B2C3D4-0000-4000-8000-000000000001"), startDate: date(1_000),
        url: "https://api.brew.coffee/v2/menu?lang=uk&q=%D0%BA%D0%B0%D0%B2%D0%B0", method: "GET",
        requestHeaders: [
            HTTPHeader(name: "Accept", value: "application/json"),
            HTTPHeader(name: "Authorization", value: HTTPHeader.redactedValue),
        ],
        state: .completed, statusCode: 200,
        responseHeaders: [HTTPHeader(name: "Content-Type", value: "application/json"), HTTPHeader(name: "Set-Cookie", value: HTTPHeader.redactedValue)],
        responseBody: HTTPBody(data: menuJSON, totalSize: menuJSON.count, contentType: "application/json"),
        duration: 0.245
    )

    static let menuJSON = Data(#"{"drinks":["Flat White","Капучино"],"open":true}"#.utf8)

    /// A binary request body, and a response cut at the capture limit (`totalSize` > bytes sent).
    static let binaryPOST = HTTPTransaction(
        id: id("A1B2C3D4-0000-4000-8000-000000000002"), startDate: date(2_000),
        url: "https://cdn.brew.coffee/upload", method: "POST",
        requestHeaders: [HTTPHeader(name: "Content-Type", value: "application/octet-stream")],
        requestBody: HTTPBody(data: allBytes, totalSize: 256, contentType: "application/octet-stream"),
        state: .completed, statusCode: 201,
        responseHeaders: [HTTPHeader(name: "Content-Type", value: "image/png")],
        responseBody: HTTPBody(data: png, totalSize: 3_145_728, contentType: "image/png"),
        duration: 1.032
    )

    static let failedRequest = HTTPTransaction(
        id: id("A1B2C3D4-0000-4000-8000-000000000003"), startDate: date(3_000),
        url: "https://api.brew.coffee/v2/orders", method: "PUT",
        state: .failed, errorDescription: "The Internet connection appears to be offline.", duration: 0.002
    )

    static let redirect = HTTPTransaction(
        id: id("A1B2C3D4-0000-4000-8000-000000000004"), startDate: date(4_000),
        url: "http://brew.coffee/menu", method: "GET",
        state: .completed, statusCode: 301,
        responseHeaders: [HTTPHeader(name: "Location", value: "https://brew.coffee/menu")],
        duration: 0.051, redirectedTo: "https://brew.coffee/menu"
    )

    static let mocked = HTTPTransaction(
        id: id("A1B2C3D4-0000-4000-8000-000000000005"), startDate: date(5_000),
        url: "https://api.brew.coffee/v2/cart", method: "GET",
        state: .completed, statusCode: 200,
        responseHeaders: fullMock.headers,
        responseBody: HTTPBody(data: fullMock.body, totalSize: fullMock.body.count, contentType: "application/json; charset=utf-8"),
        duration: 1.5, mockRuleID: fullMock.id
    )

    /// Still in flight: no status, no response, no duration.
    static let pending = HTTPTransaction(
        id: id("A1B2C3D4-0000-4000-8000-000000000006"), startDate: date(6_000),
        url: "wss://live.brew.coffee/orders", method: "GET"
    )

    // MARK: - Logs

    static let logs: [ProtocolSample] = [
        .host(LogsChannel.self, .clear),
        .device(LogsChannel.self, .history([
            LogEntry(
                id: id("B0000000-0000-4000-8000-000000000001"), date: date(10), level: .info, subsystem: "coffee.brew", category: "Checkout",
                message: "Order placed", origin: .lantern, location: "CheckoutModel.swift:87"
            ),
            LogEntry(
                id: id("B0000000-0000-4000-8000-000000000002"), date: date(20), level: .debug, subsystem: "coffee.brew", category: "Cache",
                message: "Hit for menu-v2", origin: .osLog
            ),
            LogEntry(
                id: id("B0000000-0000-4000-8000-000000000003"), date: date(30), level: .notice, subsystem: "", category: "",
                message: "Loaded 12 drinks\n  first: Flat White\n  last: Mocha", origin: .standardOutput
            ),
            LogEntry(
                id: id("B0000000-0000-4000-8000-000000000004"), date: date(40), level: .warning, subsystem: "coffee.brew.android",
                category: "OkHttp", message: "Slow response: 2,431 ms", origin: .logcat
            ),
            LogEntry(
                id: id("B0000000-0000-4000-8000-000000000005"), date: date(50), level: .error, subsystem: "coffee.brew.android",
                category: "CheckoutViewModel", message: "Payment failed\njava.io.IOException: timeout\n\tat okhttp3.RealCall.execute(RealCall.kt:154)",
                origin: .timber, location: "CheckoutViewModel.kt:112"
            ),
        ])),
        .device(LogsChannel.self, .append([
            LogEntry(
                id: id("B0000000-0000-4000-8000-000000000006"), date: date(60), level: .fault, subsystem: "coffee.brew", category: "Sync",
                message: unicode + " and a NUL \u{0000} and a bell \u{0007}", origin: .lantern, location: "Sync.swift:9"
            ),
        ])),
        .device(LogsChannel.self, .cleared),
    ]

    // MARK: - Files

    static let files: [ProtocolSample] = [
        .host(FilesChannel.self, .list(path: ""), variant: "root"),
        .host(FilesChannel.self, .list(path: "@group.coffee.brew/Library"), variant: "appGroup"),
        .host(FilesChannel.self, .list(path: "@external/files/exports"), variant: "androidExternal"),
        .host(FilesChannel.self, .read(path: "Documents/Нотатки ü.txt")),
        .host(FilesChannel.self, .readChunk(path: "Library/Caches/intro.mp4", offset: 4_194_304)),
        .host(FilesChannel.self, .delete(path: "tmp/upload-3F25.part")),
        .device(FilesChannel.self, .listing(DirectoryListing(path: "", items: [
            FileItem(name: "Documents", path: "Documents", isDirectory: true, size: 0, modified: date(-60_000), childCount: 3),
            FileItem(name: "Library", path: "Library", isDirectory: true, size: 0, modified: date(-120_000), childCount: 4),
            FileItem(name: "Latest.sqlite", path: "Latest.sqlite", isDirectory: false, size: 0, modified: nil, childCount: nil,
                     isSymbolicLink: true),
            FileItem(name: "@group.coffee.brew", path: "@group.coffee.brew", isDirectory: true, size: 0, modified: date(-30_000), childCount: 2),
            FileItem(name: "receipt 🧾.pdf", path: "receipt 🧾.pdf", isDirectory: false, size: 5_368_709_120, modified: date(-1), childCount: nil),
        ])), variant: "ios"),
        .device(FilesChannel.self, .listing(DirectoryListing(path: "", items: [
            FileItem(name: "cache", path: "cache", isDirectory: true, size: 0, modified: date(-1_000), childCount: 7),
            FileItem(name: "databases", path: "databases", isDirectory: true, size: 0, modified: date(-2_000), childCount: 2),
            FileItem(name: "files", path: "files", isDirectory: true, size: 0, modified: date(-3_000), childCount: 1),
            FileItem(name: "shared_prefs", path: "shared_prefs", isDirectory: true, size: 0, modified: date(-4_000), childCount: 2),
            FileItem(name: "@device-protected", path: "@device-protected", isDirectory: true, size: 0, modified: date(-5_000), childCount: 0),
            FileItem(name: "@external", path: "@external", isDirectory: true, size: 0, modified: date(-6_000), childCount: 2),
            FileItem(name: "@media", path: "@media", isDirectory: true, size: 0, modified: nil, childCount: 0),
        ])), variant: "android"),
        .device(FilesChannel.self, .contents(FileContents(
            path: "Documents/Нотатки ü.txt", data: Data((unicode + "\n").utf8), totalSize: 9_437_184
        ))),
        .device(FilesChannel.self, .chunk(FileChunk(path: "Library/Caches/intro.mp4", offset: 4_194_304, data: allBytes, totalSize: 4_194_560))),
        .device(FilesChannel.self, .failure(path: "../../etc/passwd", message: "That path is outside the app's sandbox.")),
    ]

    // MARK: - Push

    static let push: [ProtocolSample] = [
        .host(PushChannel.self, .refresh),
        .host(PushChannel.self, .clearDelivered),
        .host(PushChannel.self, .deliver(PushDelivery(id: id("C0000000-0000-4000-8000-000000000001"), payloadJSON: fcmPayload))),
        .device(PushChannel.self, .status(PushStatus(
            authorization: .authorized, alertsEnabled: true, badgesEnabled: true, soundsEnabled: false,
            isRegisteredForRemoteNotifications: true,
            delivered: [
                DeliveredNotification(
                    id: "9E2C4F3A-0B1D-4C6E-8F4A-9D315A1B77C2", date: date(-10_000), title: "Your order is ready",
                    subtitle: "", body: "Flat White ×2 is waiting at the counter.", categoryIdentifier: "ORDER",
                    threadIdentifier: "orders", userInfoJSON: #"{"aps":{"alert":{"body":"Flat White ×2","title":"Ready"}},"orderId":"ord_51k2m"}"#,
                    isRemote: true
                ),
                DeliveredNotification(
                    id: "reminder-1", date: date(-20_000), title: "", subtitle: "", body: "Time for coffee ☕️",
                    categoryIdentifier: "", threadIdentifier: "", userInfoJSON: nil, isRemote: false
                ),
            ]
        )), variant: "ios"),
        .device(PushChannel.self, .status(PushStatus(
            authorization: .authorized, alertsEnabled: true, badgesEnabled: true, soundsEnabled: true,
            isRegisteredForRemoteNotifications: true,
            delivered: [
                DeliveredNotification(
                    id: "orders:51", date: date(-3_000), title: "Your order is ready", subtitle: "Brew · Podil",
                    body: "Flat White ×2 is waiting at the counter.", categoryIdentifier: "status", threadIdentifier: "orders",
                    userInfoJSON: #"{"orderId":"ord_51k2m"}"#, isRemote: true, channelID: "orders"
                ),
            ],
            notificationPermission: .granted
        )), variant: "android"),
        .device(PushChannel.self, .status(PushStatus(
            authorization: .notDetermined, alertsEnabled: false, badgesEnabled: false, soundsEnabled: false,
            isRegisteredForRemoteNotifications: false, delivered: [], notificationPermission: .notGranted
        )), variant: "androidNotGranted"),
        .device(PushChannel.self, .delivery(PushDeliveryResult(
            id: id("C0000000-0000-4000-8000-000000000001"),
            outcome: .messagingService(className: "coffee.brew.push.BrewMessagingService")
        )), variant: "messagingService"),
        .device(PushChannel.self, .delivery(PushDeliveryResult(
            id: id("C0000000-0000-4000-8000-000000000002"), outcome: .localNotification(notificationID: "lantern:1")
        )), variant: "localNotification"),
        .device(PushChannel.self, .delivery(PushDeliveryResult(
            id: id("C0000000-0000-4000-8000-000000000003"),
            outcome: .failed(reason: "POST_NOTIFICATIONS isn't granted, so the notification can't be shown.")
        )), variant: "failed"),
    ]

    /// An FCM HTTP v1 `message` without a target, as the host's editor holds it.
    static let fcmPayload = """
        {
          "notification": { "title": "Your order is ready", "body": "Flat White ×2 — до стійки ☕️" },
          "data": { "orderId": "ord_51k2m", "deeplink": "brew://orders/ord_51k2m" },
          "android": { "priority": "high", "notification": { "channel_id": "orders" } }
        }
        """
}
