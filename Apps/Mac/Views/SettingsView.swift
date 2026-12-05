//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
import SwiftUI

/// Lantern › Settings. For now, only where adb is: everything else needs no setting.
struct SettingsView: View {
    @AppStorage(AndroidSettings.adbPathKey) private var adbPath = ""

    private var locator: ADBLocator { AndroidSettings.adbLocator }

    var body: some View {
        Form {
            Section {
                LabeledContent("adb") {
                    HStack {
                        TextField("adb", text: $adbPath, prompt: Text("Found automatically"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                        Button("Choose…", action: chooseADB)
                    }
                }
                status
            } header: {
                Text("Android")
            } footer: {
                Text("""
                    Lantern finds Android apps on devices and emulators with adb, from Android SDK \
                    Platform-Tools. Leave the field empty to use the one in ANDROID_HOME, Android Studio's \
                    SDK (~/Library/Android/sdk), the PATH or Homebrew.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var status: some View {
        if let adb = locator.locate() {
            Label {
                Text("Using \(adb.path)").textSelection(.enabled)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            .font(.callout)
        } else {
            Label {
                Text("adb wasn't found. Install Android SDK Platform-Tools, or choose adb above.")
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }

    private func chooseADB() {
        let panel = NSOpenPanel()
        panel.message = "Choose adb, in platform-tools inside the Android SDK."
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Android/sdk/platform-tools")
        if panel.runModal() == .OK, let url = panel.url {
            adbPath = url.path
        }
    }
}
