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
        // Embed in the app you want to inspect (debug builds only).
        .library(name: "Lantern", targets: ["Lantern"]),
        // Records Alamofire traffic through an EventMonitor. Optional: only apps that link
        // this product build Alamofire; `Lantern` itself has no dependencies.
        .library(name: "LanternAlamofire", targets: ["LanternAlamofire"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Alamofire/Alamofire.git", from: "5.10.0"),
    ],
    targets: [
        // Wire protocol and transport. Not a product: the SDK depends on it here, and the Mac
        // app compiles the same sources as its own framework target (Apps/project.yml).
        .target(name: "LanternKit"),
        .target(name: "Lantern", dependencies: ["LanternKit"]),
        .target(name: "LanternAlamofire", dependencies: ["Lantern", .product(name: "Alamofire", package: "Alamofire")]),
        .testTarget(name: "LanternKitTests", dependencies: ["LanternKit"]),
        .testTarget(name: "LanternTests", dependencies: ["Lantern", "LanternKit"]),
        .testTarget(name: "LanternAlamofireTests", dependencies: ["LanternAlamofire", "Lantern", "LanternKit"]),
    ],
    swiftLanguageModes: [.v6]
)
