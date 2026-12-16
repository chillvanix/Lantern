//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum AppInfoProvider {
    /// Defined only in Inject/'s build of these sources.
    #if LANTERN_INJECTED
    static let isInjected: Bool? = true
    #else
    static let isInjected: Bool? = nil
    #endif

    /// Needs nothing from the main thread: `device` is read there beforehand (see `Lantern.start()`).
    static func current(sessionID: UUID, plugins: [PluginID], device: DeviceDescription) -> AppInfo {
        let bundle = Bundle.main
        let appName = bundle.string(for: "CFBundleDisplayName")
            ?? bundle.string(for: "CFBundleName")
            ?? ProcessInfo.processInfo.processName

        return AppInfo(
            sessionID: sessionID,
            appName: appName,
            bundleID: bundle.bundleIdentifier ?? ProcessInfo.processInfo.processName,
            appVersion: bundle.string(for: "CFBundleShortVersionString") ?? "—",
            buildNumber: bundle.string(for: "CFBundleVersion") ?? "—",
            deviceName: device.name,
            deviceModel: device.model,
            systemName: device.systemName,
            systemVersion: device.systemVersion,
            isSimulator: device.isSimulator,
            launchDate: ProcessClock.launchDate,
            sandboxPath: FilesPlugin.defaultRoot.path,
            sdkVersion: LanternService.sdkVersion,
            protocolVersion: LanternService.protocolVersion,
            plugins: plugins,
            icon: nil, // Encoded lazily on first connect — keeps it off the launch path.
            simulatorUDID: ProcessInfo.processInfo.environment["SIMULATOR_UDID"],
            locale: Locale.current.identifier,
            timeZone: TimeZone.current.identifier,
            isInjected: isInjected,
            capabilities: plugins.contains(.network) ? [AppCapability.responseMocks] : []
        )
    }
}

struct DeviceDescription: Sendable {
    var name: String
    var model: String
    var systemName: String
    var systemVersion: String
    var isSimulator: Bool
    var appIcon: Data?

    /// Runs off the main thread (`UIImage` and `NSWorkspace` icons are thread-safe), so the first
    /// hello doesn't wait for an app that is busy launching.
    static var iconPNG: Data? {
        #if canImport(UIKit)
        iOSAppIcon()
        #else
        macAppIcon()
        #endif
    }

    #if canImport(UIKit)
    @MainActor
    static var current: DeviceDescription { read() }
    #else
    /// Off the main thread: `Host.current()` can wait on a name lookup.
    static var current: DeviceDescription { read() }
    #endif

    #if canImport(UIKit)
    @MainActor
    #endif
    private static func read() -> DeviceDescription {
        let environment = ProcessInfo.processInfo.environment
        #if canImport(UIKit)
        let device = UIDevice.current
        #if targetEnvironment(simulator)
        return DeviceDescription(
            name: environment["SIMULATOR_DEVICE_NAME"] ?? device.name,
            model: environment["SIMULATOR_MODEL_IDENTIFIER"] ?? device.model,
            systemName: device.systemName,
            systemVersion: device.systemVersion,
            isSimulator: true,
            appIcon: nil
        )
        #else
        return DeviceDescription(
            name: device.name,
            model: machineIdentifier() ?? device.model,
            systemName: device.systemName,
            systemVersion: device.systemVersion,
            isSimulator: false,
            appIcon: nil
        )
        #endif
        #else
        _ = environment
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceDescription(
            name: Host.current().localizedName ?? "Mac",
            model: sysctlString("hw.model") ?? "Mac",
            systemName: "macOS",
            systemVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            isSimulator: false,
            appIcon: nil
        )
        #endif
    }

    #if canImport(UIKit)
    private static func iOSAppIcon() -> Data? {
        guard
            let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
            let primary = icons["CFBundlePrimaryIcon"] as? [String: Any]
        else { return nil }
        let names = (primary["CFBundleIconFiles"] as? [String] ?? []).reversed() + [primary["CFBundleIconName"] as? String].compactMap { $0 }
        for name in names {
            if let image = UIImage(named: name) {
                return image.pngData()
            }
        }
        return nil
    }

    private static func machineIdentifier() -> String? {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { buffer in
            String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8)
        }
    }
    #elseif canImport(AppKit)
    private static func macAppIcon() -> Data? {
        let image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        var rect = NSRect(x: 0, y: 0, width: 256, height: 256)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(bytes: buffer.prefix { $0 != 0 }, encoding: .utf8)
    }
    #endif
}

enum ProcessClock {
    /// When this process started, read from the kernel (falls back to "now").
    static let launchDate: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return .now }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }()
}

private extension Bundle {
    func string(for key: String) -> String? {
        (object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}
