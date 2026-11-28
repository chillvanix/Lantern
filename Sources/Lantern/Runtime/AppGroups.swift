//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import MachO

/// Finds the App Groups the app belongs to, so their defaults and containers can be shown.
enum AppGroups {
    private static let entitlement = "com.apple.security.application-groups"

    /// Configured groups plus detected ones, keeping only those the system resolves.
    static func containers(configured: [String]) -> [String: URL] {
        let identifiers = Set(configured + detected())
        return identifiers.reduce(into: [:]) { result, identifier in
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
                result[identifier] = url
            }
        }
    }

    /// Simulator builds carry their entitlements in a `__TEXT,__entitlements` section of the
    /// executable; development-signed device builds list them in the embedded profile.
    static func detected() -> [String] {
        groups(inEntitlements: executableEntitlements()) + groups(inEntitlements: profileEntitlements())
    }

    static func groups(inEntitlements data: Data?) -> [String] {
        guard let data,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return [] }
        return (plist[entitlement] as? [String] ?? []).filter { !$0.contains("*") }
    }

    private static func executableEntitlements() -> Data? {
        guard let header = _dyld_get_image_header(0) else { return nil }
        var size: UInt = 0
        let raw = header.withMemoryRebound(to: mach_header_64.self, capacity: 1) {
            getsectiondata($0, "__TEXT", "__entitlements", &size)
        }
        guard let raw, size > 0 else { return nil }
        return Data(bytes: raw, count: Int(size))
    }

    private static func profileEntitlements() -> Data? {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let text = FileManager.default.contents(atPath: path).flatMap({ String(data: $0, encoding: .isoLatin1) }),
              let start = text.range(of: "<plist"), let end = text.range(of: "</plist>"),
              let profile = try? PropertyListSerialization.propertyList(
                  from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil
              ) as? [String: Any],
              let entitlements = profile["Entitlements"]
        else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .binary, options: 0)
    }
}
