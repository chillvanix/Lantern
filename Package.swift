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
        // The Mac app's model below the UI: finding apps (loopback, usbmuxd, adb), requests
        // that wait for the app's answer, the response mock rules and the push payload checks.
        // A package target, built into the app like LanternKit, so that `swift test` covers
        // what the window and the MCP tools both rely on.
        .target(name: "LanternHost", dependencies: ["LanternKit"]),
        // The Mac app's MCP server and the `lantern-mcp` bridge it ships (Apps/project.yml
        // builds both from these sources). No products: app developers adding the SDK never
        // see or build them.
        .target(name: "LanternMCP", dependencies: ["LanternKit"]),
        .executableTarget(name: "lantern-mcp", dependencies: ["LanternMCP"]),
        .testTarget(name: "LanternKitTests", dependencies: ["LanternKit"]),
        .testTarget(name: "LanternTests", dependencies: ["Lantern", "LanternKit"]),
        .testTarget(name: "LanternHostTests", dependencies: ["LanternHost", "LanternKit"]),
        // Depends on the bridge so `swift test` builds it: the end-to-end test runs the binary.
        // LanternHost gives the fake inspector the real mock store, checks and all.
        .testTarget(name: "LanternMCPTests", dependencies: ["LanternMCP", "LanternHost", "LanternKit", "lantern-mcp"]),
    ],
    swiftLanguageModes: [.v6]
)
