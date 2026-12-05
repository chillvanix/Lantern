//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Testing
@testable import LanternHost

@Suite("What adb prints")
struct ADBOutputTests {
    // MARK: adb devices -l

    @Test func readsTheLongDeviceList() {
        let text = """
            * daemon not running; starting now at tcp:5037
            * daemon started successfully
            List of devices attached
            emulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:18
            R5CT1234ABC            device usb:1-1 product:e3qxxx model:SM_S928B device:e3q transport_id:19
            0A1B2C3D4E5F           unauthorized usb:1-2 transport_id:20
            emulator-5556          offline transport_id:21

            """
        let devices = ADBDevice.parseList(text)
        #expect(devices.map(\.serial) == ["emulator-5554", "R5CT1234ABC", "0A1B2C3D4E5F", "emulator-5556"])
        #expect(devices.map(\.state) == [.online, .online, .unauthorized, .offline])
        #expect(devices.map(\.isEmulator) == [true, false, false, true])
        // adb writes spaces in a model name as underscores.
        #expect(devices[1].displayName == "SM S928B")
        #expect(devices[2].displayName == "0A1B2C3D4E5F")
    }

    @Test func readsStatesWithoutAModel() {
        let devices = ADBDevice.parseList("""
            List of devices attached
            0123456789ABCDEF       no permissions (missing udev rules? user is in the plugdev group); see [http://developer.android.com/tools/device.html]
            192.168.1.20:5555      authorizing transport_id:3
            """)
        #expect(devices.map(\.state) == [.noPermissions, .authorizing])
        #expect(devices.allSatisfy { $0.model == nil })
    }

    @Test func anEmptyListHasNoDevices() {
        #expect(ADBDevice.parseList("List of devices attached\n\n").isEmpty)
        #expect(ADBDevice.parseList("").isEmpty)
    }

    // MARK: /proc/net/unix

    @Test func findsListeningLanternSocketsOnly() {
        let text = """
            Num       RefCount Protocol Flags    Type St Inode Path
            0000000000000000: 00000003 00000000 00000000 0005 03 11163 /dev/socket/adbd
            0000000000000000: 00000002 00000000 00010000 0001 01 34090 @lantern_coffee.brew.android_5863
            0000000000000000: 00000003 00000000 00000000 0001 03 34101 @lantern_coffee.brew.android_5863
            0000000000000000: 00000002 00000000 00010000 0001 01 34120 @webview_devtools_remote_5863
            0000000000000000: 00000002 00000000 00010000 0001 01 34121 /data/local/tmp/lantern_not_abstract_1
            0000000000000000: 00000002 00000000 00010000 0001 01 34122 @lantern_my_app_with_underscores_77
            0000000000000000: 00000002 00000000 00010000 0001 01 34123 @lantern_nopid_
            0000000000000000: 00000002 00000000 00010000 0001 01 34124 @lantern_coffee.brew.android_5863
            """
        let sockets = AndroidAppSocket.parseTable(text)
        #expect(sockets == [
            AndroidAppSocket(name: "lantern_coffee.brew.android_5863", packageName: "coffee.brew.android", pid: 5_863),
            AndroidAppSocket(name: "lantern_my_app_with_underscores_77", packageName: "my_app_with_underscores", pid: 77),
        ])
    }

    @Test func readsASocketNameBack() {
        #expect(AndroidAppSocket(name: "lantern_dev.lantern.demo_12345")?.packageName == "dev.lantern.demo")
        #expect(AndroidAppSocket(name: "lantern_dev.lantern.demo_12345")?.pid == 12_345)
        #expect(AndroidAppSocket(name: "lantern__12") == nil)
        #expect(AndroidAppSocket(name: "lantern_pkg_0") == nil)
        #expect(AndroidAppSocket(name: "lantern_pkg_x1") == nil)
        #expect(AndroidAppSocket(name: "chrome_devtools_remote") == nil)
    }

    // MARK: adb forward --list

    @Test func readsTheForwardList() {
        let forwards = ADBForward.parseList("""
            emulator-5554 tcp:54321 localabstract:lantern_coffee.brew_5863
            emulator-5554 tcp:9222 localabstract:chrome_devtools_remote
            R5CT1234ABC tcp:8081 tcp:8081
            R5CT1234ABC localfilesystem:/tmp/x localabstract:lantern_a_1
            """)
        #expect(forwards.map(\.localPort) == [54_321, 9_222, 8_081])
        #expect(forwards.map(\.lanternSocketName) == ["lantern_coffee.brew_5863", nil, nil])
    }
}
