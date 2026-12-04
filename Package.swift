// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lantern",
    platforms: [
        // iOS 18 / macOS 15: the transport's actors run on their NWConnection queues and
        // enter from Network.framework callbacks with `assumeIsolated`. Before these
        // releases the runtime can't recognise a dispatch queue as the current executor
        // and traps (SE-0424, `checkIsolated`).
        .iOS(.v18),
        .macOS(.v15),
        .macCatalyst(.v18),
        .tvOS(.v18),
        .visionOS(.v2),
    ],
    products: [
        // Embed in the app you want to inspect (debug builds only). No dependencies: Alamofire
        // and other stacks plug in with a few lines on the app's side (see the README).
        .library(name: "Lantern", targets: ["Lantern"]),
    ],
    targets: [
        // Wire protocol and transport. Not a product: the SDK depends on it here, and the Mac
        // app compiles the same sources as its own framework target (Apps/project.yml).
        .target(name: "LanternKit"),
        .target(name: "Lantern", dependencies: ["LanternKit"]),
        // The Mac app's model below the UI: finding apps (loopback, usbmuxd, adb) and the
        // push payload checks. A package target, built into the app like LanternKit, so that
        // `swift test` covers it.
        .target(name: "LanternHost", dependencies: ["LanternKit"]),
        .testTarget(name: "LanternKitTests", dependencies: ["LanternKit"]),
        .testTarget(name: "LanternTests", dependencies: ["Lantern", "LanternKit"]),
        .testTarget(name: "LanternHostTests", dependencies: ["LanternHost", "LanternKit"]),
    ],
    swiftLanguageModes: [.v6]
)
