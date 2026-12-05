//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import SwiftUI

/// Shown when nothing is selected: what Lantern is and how to wire it up.
struct WelcomeView: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                LanternGlow()
                    .padding(.top, 36)

                VStack(spacing: 8) {
                    Text("Waiting for apps")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("Any Simulator app can be inspected as it is. On a cabled iPhone, apps with the Lantern SDK appear automatically.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 480)
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "iphone.badge.play").foregroundStyle(Color.lantern)
                        Text("In a Simulator or emulator: no code changes").font(.headline)
                    }
                    Text("""
                        Pick an installed app and Lantern relaunches it with the inspector inside. Nothing to add to \
                        the project. On Android, any debuggable app on an emulator or a device.
                        """)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            workspace.isShowingSimulatorApps = true
                        } label: {
                            Label("Inspect a Simulator App…", systemImage: "play.fill")
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        Button {
                            workspace.isShowingAndroidApps = true
                        } label: {
                            Text("Inspect an Android App…")
                                .padding(.horizontal, 6)
                        }
                        .buttonStyle(.bordered)
                    }
                    .controlSize(.large)
                }
                .padding(22)
                .frame(maxWidth: 560, alignment: .leading)
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.hairline.opacity(0.6), lineWidth: 0.5))

                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 8) {
                        Image(systemName: "cable.connector").foregroundStyle(Color.lantern)
                        Text("On an iPhone: add the SDK").font(.headline)
                    }
                    SetupStep(number: 1, title: "Add the package", detail: "File › Add Package Dependencies… then pick the **Lantern** library.",
                              code: "https://github.com/chillvanix/Lantern")
                    SetupStep(number: 2, title: "Start it in debug builds", detail: "Call it once, as early as possible.",
                              code: "#if DEBUG\nLantern.start()\n#endif")
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(.green)
                        Text("""
                            That's all: the app appears here when the device is connected by cable (and in any Simulator, without relaunching). \
                            No Info.plist keys, no permission prompts — the app only listens on loopback, so nothing on your network can reach it.
                            """)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 38)
                }
                .padding(22)
                .frame(maxWidth: 560)
                .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.hairline.opacity(0.6), lineWidth: 0.5))

                Button {
                    workspace.openDemo()
                } label: {
                    Label("Explore the Demo App", systemImage: "sparkles")
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.bottom, 36)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
        }
    }
}

private struct LanternGlow: View {
    @State private var breathing = false

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .frame(width: 128, height: 128)
            .background {
                Circle()
                    .fill(RadialGradient(
                        colors: [Color.lantern.opacity(0.55), Color.lantern.opacity(0.12), .clear],
                        center: .center, startRadius: 10, endRadius: 150
                    ))
                    .frame(width: 300, height: 300)
                    .scaleEffect(breathing ? 1.1 : 0.9)
            }
            .onAppear {
                withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { breathing = true }
            }
    }
}

private struct SetupStep: View {
    let number: Int
    let title: String
    let detail: LocalizedStringKey
    let code: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.lantern.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .top) {
                    Text(code)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CopyButton(text: { code })
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
                .padding(10)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }
}
