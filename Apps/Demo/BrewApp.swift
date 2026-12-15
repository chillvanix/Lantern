//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#if !NO_LANTERN
import Lantern
#endif
import SwiftData
import SwiftUI
import UserNotifications

/// A tiny coffee-ordering app that exists to give Lantern something to look at.
/// Every button does something real: writes defaults, hits public APIs, logs, writes files.
@main
struct BrewApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        #if DEBUG && !NO_LANTERN
        // Every session the app creates is recorded and can be mocked: URLSession.shared,
        // DemoAPI's own, Alamofire's and Moya's. (LanternMonitor stands down while this is
        // on; without it, Alamofire would be observed through the monitor instead.)
        Lantern.start(.init(interceptsAllSessions: true))
        #endif
        #if DEBUG
        Lantern.log("Brew launched", level: .notice, category: "App")
        print("Brew: print() works too — stdout is mirrored into Lantern")
        NSLog("Brew: NSLog has no subsystem, but it comes from the app, so it's kept")
        #endif
    }

    var body: some Scene {
        WindowGroup {
            PlaygroundView()
        }
        .modelContainer(for: Order.self)
    }
}

/// Handles pushes the way a real app would, logging each step so the round trip is
/// visible in Lantern: send from the Push tab → see it in Logs.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "RATE_ORDER", actions: [
                UNNotificationAction(identifier: "LOVE", title: "Loved it ❤️"),
                UNNotificationAction(identifier: "MEH", title: "Could be better"),
            ], intentIdentifiers: []),
        ])
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            Lantern.log("Notification permission: \(granted ? "granted" : "not granted")", category: "Push")
        }
        return true
    }

    /// Foreground: without this, pushes arriving while the app is open are silently dropped.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let content = notification.request.content
        Lantern.log("Push in foreground: \(content.title.isEmpty ? content.body : content.title)", category: "Push")
        return [.banner, .list, .sound, .badge]
    }

    /// Tap on a notification or one of its actions, including when it launched the app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let userInfo = response.notification.request.content.userInfo
        let action = response.actionIdentifier == UNNotificationDefaultActionIdentifier ? "tap" : response.actionIdentifier
        Lantern.log("Push opened (\(action))", level: .notice, category: "Push")
        if let link = userInfo["deeplink"] as? String {
            Lantern.log("Routing to \(link)", category: "Navigation")
        }
    }
}
