//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Testing

/// How the Android session test finds a button in `uiautomator dump`: by its label, in the
/// app under test, and only where a tap reaches it rather than a bar drawn over it.
@Suite("UI hierarchy")
struct UIHierarchyTests {
    /// Trimmed from a real dump of the demo on a 1080×2400 emulator, with the status line
    /// uiautomator prints after the XML.
    private let dump = """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0">\
        <node text="" package="dev.lantern.demo" bounds="[0,0][1080,2400]">\
        <node text="Log.i" package="dev.lantern.demo" bounds="[500,265][581,318]" />\
        <node text="Save a receipt" package="dev.lantern.demo" bounds="[425,1095][655,1148]" />\
        <node text="Post an order notification" package="dev.lantern.demo" bounds="[334,2261][747,2314]" />\
        <node text="Close" package="com.android.systemui" bounds="[0,1000][100,1040]" />\
        </node></hierarchy>UI hierchary dumped to: /dev/stdout
        """

    @Test func readsEveryNodeAndTheScreenFromTheFirst() throws {
        let hierarchy = try #require(UIHierarchy(xml: dump))
        #expect(hierarchy.nodes.count == 5)
        #expect(hierarchy.screen == UIHierarchy.Bounds(left: 0, top: 0, right: 1080, bottom: 2400))
    }

    @Test func aButtonInTheMiddleIsTappedInItsMiddle() throws {
        let hierarchy = try #require(UIHierarchy(xml: dump))
        #expect(hierarchy.location(ofText: "Save a receipt", in: "dev.lantern.demo") == .reachable(x: 540, y: 1121))
    }

    @Test func buttonsUnderTheBarsAreNotReachableYet() throws {
        let hierarchy = try #require(UIHierarchy(xml: dump))
        #expect(hierarchy.location(ofText: "Log.i", in: "dev.lantern.demo") == .nearTheTop(x: 540, y: 291))
        #expect(hierarchy.location(ofText: "Post an order notification", in: "dev.lantern.demo") == .nearTheBottom(x: 540, y: 2287))
    }

    @Test func onlyTheAppUnderTestsNodesCount() throws {
        let hierarchy = try #require(UIHierarchy(xml: dump))
        #expect(hierarchy.location(ofText: "Close", in: "dev.lantern.demo") == .offScreen)
        #expect(hierarchy.location(ofText: "Close", in: "com.android.systemui") == .reachable(x: 50, y: 1020))
    }

    @Test func outputWithoutAHierarchyIsRejected() {
        #expect(UIHierarchy(xml: "ERROR: could not get idle state.") == nil)
        #expect(UIHierarchy(xml: "Killed") == nil)
    }
}
