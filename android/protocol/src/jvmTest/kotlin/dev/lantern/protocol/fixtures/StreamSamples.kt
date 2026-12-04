//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.fixtures

import dev.lantern.protocol.DeliveredNotification
import dev.lantern.protocol.DirectoryListing
import dev.lantern.protocol.FileChunk
import dev.lantern.protocol.FileContents
import dev.lantern.protocol.FileItem
import dev.lantern.protocol.FilesChannel
import dev.lantern.protocol.FilesDeviceMessage
import dev.lantern.protocol.FilesHostMessage
import dev.lantern.protocol.HttpBody
import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.HttpTransaction
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogLevel
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.LogsHostMessage
import dev.lantern.protocol.MockRule
import dev.lantern.protocol.NetworkChannel
import dev.lantern.protocol.NetworkDeviceMessage
import dev.lantern.protocol.NetworkHostMessage
import dev.lantern.protocol.NotificationPermission
import dev.lantern.protocol.PushChannel
import dev.lantern.protocol.PushDelivery
import dev.lantern.protocol.PushDeliveryResult
import dev.lantern.protocol.PushDeviceMessage
import dev.lantern.protocol.PushHostMessage
import dev.lantern.protocol.PushStatus
import dev.lantern.protocol.fixtures.ProtocolSample.Companion.device
import dev.lantern.protocol.fixtures.ProtocolSample.Companion.host
import dev.lantern.protocol.fixtures.ProtocolSamples.UNICODE
import dev.lantern.protocol.fixtures.ProtocolSamples.allBytes
import dev.lantern.protocol.fixtures.ProtocolSamples.date
import dev.lantern.protocol.fixtures.ProtocolSamples.id
import dev.lantern.protocol.fixtures.ProtocolSamples.png
import kotlinx.io.bytestring.encodeToByteString

/** The network, logs, files and push samples (see [ProtocolSamples]). */
internal object StreamSamples {
    // MARK: - Network

    private val fullMock = MockRule(
        id = id("3F2504E0-4F89-11D3-9A0C-0305E82C3301"), isEnabled = true, name = "Empty cart ✨", method = "GET",
        urlPattern = "https://api.brew.coffee/v2/cart*", statusCode = 200,
        headers = listOf(HttpHeader("Content-Type", "application/json; charset=utf-8")),
        body = """{"items":[],"note":"порожньо"}""".encodeToByteString(), delay = 1.5,
    )

    /** Every optional left out: any method, no name, headers or body, no delay. */
    private val minimalMock = MockRule(id = id("3F2504E0-4F89-11D3-9A0C-0305E82C3302"), isEnabled = false, urlPattern = "*/analytics/*", statusCode = 204)

    private val menuJson = """{"drinks":["Flat White","Капучино"],"open":true}""".encodeToByteString()

    private val completedGet = HttpTransaction(
        id = id("A1B2C3D4-0000-4000-8000-000000000001"), startDate = date(1_000),
        url = "https://api.brew.coffee/v2/menu?lang=uk&q=%D0%BA%D0%B0%D0%B2%D0%B0", method = "GET",
        requestHeaders = listOf(HttpHeader("Accept", "application/json"), HttpHeader("Authorization", HttpHeader.REDACTED_VALUE)),
        state = HttpTransaction.State.Completed, statusCode = 200,
        responseHeaders = listOf(HttpHeader("Content-Type", "application/json"), HttpHeader("Set-Cookie", HttpHeader.REDACTED_VALUE)),
        responseBody = HttpBody(menuJson, menuJson.size.toLong(), "application/json"),
        duration = 0.245,
    )

    /** A binary request body, and a response cut at the capture limit. */
    private val binaryPost = HttpTransaction(
        id = id("A1B2C3D4-0000-4000-8000-000000000002"), startDate = date(2_000),
        url = "https://cdn.brew.coffee/upload", method = "POST",
        requestHeaders = listOf(HttpHeader("Content-Type", "application/octet-stream")),
        requestBody = HttpBody(allBytes, 256, "application/octet-stream"),
        state = HttpTransaction.State.Completed, statusCode = 201,
        responseHeaders = listOf(HttpHeader("Content-Type", "image/png")),
        responseBody = HttpBody(png, 3_145_728, "image/png"),
        duration = 1.032,
    )

    private val failedRequest = HttpTransaction(
        id = id("A1B2C3D4-0000-4000-8000-000000000003"), startDate = date(3_000),
        url = "https://api.brew.coffee/v2/orders", method = "PUT",
        state = HttpTransaction.State.Failed, errorDescription = "The Internet connection appears to be offline.", duration = 0.002,
    )

    private val redirect = HttpTransaction(
        id = id("A1B2C3D4-0000-4000-8000-000000000004"), startDate = date(4_000),
        url = "http://brew.coffee/menu", method = "GET",
        state = HttpTransaction.State.Completed, statusCode = 301,
        responseHeaders = listOf(HttpHeader("Location", "https://brew.coffee/menu")),
        duration = 0.051, redirectedTo = "https://brew.coffee/menu",
    )

    private val mocked = HttpTransaction(
        id = id("A1B2C3D4-0000-4000-8000-000000000005"), startDate = date(5_000),
        url = "https://api.brew.coffee/v2/cart", method = "GET",
        state = HttpTransaction.State.Completed, statusCode = 200,
        responseHeaders = fullMock.headers,
        responseBody = HttpBody(fullMock.body, fullMock.body.size.toLong(), "application/json; charset=utf-8"),
        duration = 1.5, mockRuleId = fullMock.id,
    )

    /** Still in flight: no status, no response, no duration. */
    private val pending = HttpTransaction(
        id = id("A1B2C3D4-0000-4000-8000-000000000006"), startDate = date(6_000), url = "wss://live.brew.coffee/orders", method = "GET",
    )

    val network = listOf(
        host(NetworkChannel, NetworkHostMessage.Clear),
        host(NetworkChannel, NetworkHostMessage.SetMocks(listOf(fullMock, minimalMock))),
        host(NetworkChannel, NetworkHostMessage.SetMocks(emptyList()), variant = "empty"),
        device(NetworkChannel, NetworkDeviceMessage.History(listOf(completedGet, binaryPost, failedRequest, redirect, mocked, pending))),
        device(NetworkChannel, NetworkDeviceMessage.History(emptyList()), variant = "empty"),
        device(NetworkChannel, NetworkDeviceMessage.Update(listOf(completedGet))),
        device(NetworkChannel, NetworkDeviceMessage.Cleared),
    )

    // MARK: - Logs

    val logs = listOf(
        host(LogsChannel, LogsHostMessage.Clear),
        device(
            LogsChannel,
            LogsDeviceMessage.History(
                listOf(
                    LogEntry(
                        id("B0000000-0000-4000-8000-000000000001"), date(10), LogLevel.Info, "coffee.brew", "Checkout",
                        "Order placed", LogEntry.Origin.Lantern, "CheckoutModel.swift:87",
                    ),
                    LogEntry(
                        id("B0000000-0000-4000-8000-000000000002"), date(20), LogLevel.Debug, "coffee.brew", "Cache",
                        "Hit for menu-v2", LogEntry.Origin.OsLog,
                    ),
                    LogEntry(
                        id("B0000000-0000-4000-8000-000000000003"), date(30), LogLevel.Notice, "", "",
                        "Loaded 12 drinks\n  first: Flat White\n  last: Mocha", LogEntry.Origin.StandardOutput,
                    ),
                    LogEntry(
                        id("B0000000-0000-4000-8000-000000000004"), date(40), LogLevel.Warning, "coffee.brew.android", "OkHttp",
                        "Slow response: 2,431 ms", LogEntry.Origin.Logcat,
                    ),
                    LogEntry(
                        id("B0000000-0000-4000-8000-000000000005"), date(50), LogLevel.Error, "coffee.brew.android", "CheckoutViewModel",
                        "Payment failed\njava.io.IOException: timeout\n\tat okhttp3.RealCall.execute(RealCall.kt:154)",
                        LogEntry.Origin.Timber, "CheckoutViewModel.kt:112",
                    ),
                ),
            ),
        ),
        device(
            LogsChannel,
            LogsDeviceMessage.Append(
                listOf(
                    LogEntry(
                        id("B0000000-0000-4000-8000-000000000006"), date(60), LogLevel.Fault, "coffee.brew", "Sync",
                        "$UNICODE and a NUL \u0000 and a bell \u0007", LogEntry.Origin.Lantern, "Sync.swift:9",
                    ),
                ),
            ),
        ),
        device(LogsChannel, LogsDeviceMessage.Cleared),
    )

    // MARK: - Files

    private fun directory(name: String, modified: Long?, childCount: Int) =
        FileItem(name, name, isDirectory = true, size = 0, modified = modified?.let(::date), childCount = childCount)

    val files = listOf(
        host(FilesChannel, FilesHostMessage.List(""), variant = "root"),
        host(FilesChannel, FilesHostMessage.List("@group.coffee.brew/Library"), variant = "appGroup"),
        host(FilesChannel, FilesHostMessage.List("@external/files/exports"), variant = "androidExternal"),
        host(FilesChannel, FilesHostMessage.Read("Documents/Нотатки ü.txt")),
        host(FilesChannel, FilesHostMessage.ReadChunk("Library/Caches/intro.mp4", offset = 4_194_304)),
        host(FilesChannel, FilesHostMessage.Delete("tmp/upload-3F25.part")),
        device(
            FilesChannel,
            FilesDeviceMessage.Listing(
                DirectoryListing(
                    "",
                    listOf(
                        directory("Documents", -60_000, 3),
                        directory("Library", -120_000, 4),
                        FileItem("Latest.sqlite", "Latest.sqlite", isDirectory = false, size = 0, isSymbolicLink = true),
                        directory("@group.coffee.brew", -30_000, 2),
                        FileItem("receipt 🧾.pdf", "receipt 🧾.pdf", isDirectory = false, size = 5_368_709_120, modified = date(-1)),
                    ),
                ),
            ),
            variant = "ios",
        ),
        device(
            FilesChannel,
            FilesDeviceMessage.Listing(
                DirectoryListing(
                    "",
                    listOf(
                        directory("cache", -1_000, 7),
                        directory("databases", -2_000, 2),
                        directory("files", -3_000, 1),
                        directory("shared_prefs", -4_000, 2),
                        directory("@device-protected", -5_000, 0),
                        directory("@external", -6_000, 2),
                        directory("@media", null, 0),
                    ),
                ),
            ),
            variant = "android",
        ),
        device(
            FilesChannel,
            FilesDeviceMessage.Contents(FileContents("Documents/Нотатки ü.txt", "$UNICODE\n".encodeToByteString(), totalSize = 9_437_184)),
        ),
        device(FilesChannel, FilesDeviceMessage.Chunk(FileChunk("Library/Caches/intro.mp4", 4_194_304, allBytes, totalSize = 4_194_560))),
        device(FilesChannel, FilesDeviceMessage.Failure("../../etc/passwd", "That path is outside the app's sandbox.")),
    )

    // MARK: - Push

    /** An FCM HTTP v1 `message` without a target, as the host's editor holds it. */
    private val fcmPayload = """
        {
          "notification": { "title": "Your order is ready", "body": "Flat White ×2 — до стійки ☕️" },
          "data": { "orderId": "ord_51k2m", "deeplink": "brew://orders/ord_51k2m" },
          "android": { "priority": "high", "notification": { "channel_id": "orders" } }
        }
    """.trimIndent()

    val push = listOf(
        host(PushChannel, PushHostMessage.Refresh),
        host(PushChannel, PushHostMessage.ClearDelivered),
        host(PushChannel, PushHostMessage.Deliver(PushDelivery(id("C0000000-0000-4000-8000-000000000001"), fcmPayload))),
        device(
            PushChannel,
            PushDeviceMessage.Status(
                PushStatus(
                    authorization = PushStatus.Authorization.Authorized, alertsEnabled = true, badgesEnabled = true, soundsEnabled = false,
                    isRegisteredForRemoteNotifications = true,
                    delivered = listOf(
                        DeliveredNotification(
                            id = "9E2C4F3A-0B1D-4C6E-8F4A-9D315A1B77C2", date = date(-10_000), title = "Your order is ready",
                            subtitle = "", body = "Flat White ×2 is waiting at the counter.", categoryIdentifier = "ORDER",
                            threadIdentifier = "orders",
                            userInfoJson = """{"aps":{"alert":{"body":"Flat White ×2","title":"Ready"}},"orderId":"ord_51k2m"}""",
                            isRemote = true,
                        ),
                        DeliveredNotification(
                            id = "reminder-1", date = date(-20_000), title = "", subtitle = "", body = "Time for coffee ☕️",
                            categoryIdentifier = "", threadIdentifier = "", userInfoJson = null, isRemote = false,
                        ),
                    ),
                ),
            ),
            variant = "ios",
        ),
        device(
            PushChannel,
            PushDeviceMessage.Status(
                PushStatus(
                    authorization = PushStatus.Authorization.Authorized, alertsEnabled = true, badgesEnabled = true, soundsEnabled = true,
                    isRegisteredForRemoteNotifications = true,
                    delivered = listOf(
                        DeliveredNotification(
                            id = "orders:51", date = date(-3_000), title = "Your order is ready", subtitle = "Brew · Podil",
                            body = "Flat White ×2 is waiting at the counter.", categoryIdentifier = "status", threadIdentifier = "orders",
                            userInfoJson = """{"orderId":"ord_51k2m"}""", isRemote = true, channelId = "orders",
                        ),
                    ),
                    notificationPermission = NotificationPermission.Granted,
                ),
            ),
            variant = "android",
        ),
        device(
            PushChannel,
            PushDeviceMessage.Status(
                PushStatus(
                    authorization = PushStatus.Authorization.NotDetermined, alertsEnabled = false, badgesEnabled = false,
                    soundsEnabled = false, isRegisteredForRemoteNotifications = false, delivered = emptyList(),
                    notificationPermission = NotificationPermission.NotGranted,
                ),
            ),
            variant = "androidNotGranted",
        ),
        device(
            PushChannel,
            PushDeviceMessage.Delivery(
                PushDeliveryResult(
                    id("C0000000-0000-4000-8000-000000000001"),
                    PushDeliveryResult.Outcome.MessagingService("coffee.brew.push.BrewMessagingService"),
                ),
            ),
            variant = "messagingService",
        ),
        device(
            PushChannel,
            PushDeviceMessage.Delivery(
                PushDeliveryResult(id("C0000000-0000-4000-8000-000000000002"), PushDeliveryResult.Outcome.LocalNotification("lantern:1")),
            ),
            variant = "localNotification",
        ),
        device(
            PushChannel,
            PushDeviceMessage.Delivery(
                PushDeliveryResult(
                    id("C0000000-0000-4000-8000-000000000003"),
                    PushDeliveryResult.Outcome.Failed("POST_NOTIFICATIONS isn't granted, so the notification can't be shown."),
                ),
            ),
            variant = "failed",
        ),
    )
}
