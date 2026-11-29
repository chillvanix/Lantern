// swift-tools-version: 6.0
import PackageDescription

// libLanternInject.dylib: the Lantern SDK as a library the Mac app inserts into any Simulator
// app at launch (`SIMCTL_CHILD_DYLD_INSERT_LIBRARIES`), so apps without the SDK can be
// inspected too. Built by Scripts/build-inject.sh and shipped inside Lantern.app. Separate
// from the root package on purpose: app developers never see it, and `unsafeFlags` here
// can't break anyone's dependency resolution.
let package = Package(
    name: "LanternInject",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "LanternInject", type: .dynamic, targets: ["LanternInjectLoader"]),
    ],
    targets: [
        // The SDK's own sources (symlinks), compiled under other module names: their Swift
        // and Objective-C class names then can't collide with an app that embeds the SDK.
        .target(name: "LanternInjectedKit"),
        .target(
            name: "LanternInjected",
            dependencies: ["LanternInjectedKit"],
            swiftSettings: [.unsafeFlags(["-module-alias", "LanternKit=LanternInjectedKit"]), .define("LANTERN_INJECTED")]
        ),
        .target(name: "LanternInject", dependencies: ["LanternInjected"]),
        // The constructor that runs when dyld loads the library, before the app's `main`.
        .target(name: "LanternInjectLoader", dependencies: ["LanternInject"]),
    ],
    swiftLanguageModes: [.v6]
)
