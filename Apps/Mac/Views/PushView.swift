//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
import LanternKit
import SwiftUI

struct PushView: View {
    enum Panel: String, CaseIterable, Identifiable {
        case sent = "Sent", delivered = "Notification Center"
        var id: Self { self }
    }

    let session: Session

    @State private var template: PushTemplate?
    @State private var panel = Panel.sent

    private var store: PushStore { session.push }

    var body: some View {
        if session.canSendPush {
            VStack(spacing: 0) {
                StatusBar(session: session)
                HSplitView {
                    editor
                        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    sidePanel
                        .frame(minWidth: 300, idealWidth: 380, maxWidth: 560, maxHeight: .infinity)
                }
            }
            .onAppear { session.refreshPushStatus() }
        } else {
            ContentUnavailableView {
                Label("Simulator Only, for Now", systemImage: "bell.slash")
            } description: {
                Text("""
                    Lantern sends pushes to apps running in a Simulator, through the real system path. \
                    Physical devices need an APNs key and are on the roadmap.
                    """)
            }
        }
    }

    // MARK: - Editor

    private var editor: some View {
        @Bindable var store = store
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(PushTemplate.all) { template in
                        Button {
                            self.template = template
                            store.draft = template.payload.prettyJSON
                        } label: {
                            Label(template.title, systemImage: template.symbol)
                        }
                    }
                } label: {
                    Label(template?.title ?? "Templates", systemImage: "doc.on.clipboard")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button("Format") { store.draft = store.draft.prettyJSON }
                    .disabled(validation != nil)
                Spacer()
                ValidationLabel(error: validation, size: store.draft.utf8.count)
            }
            .controlSize(.small)
            .filterBar()

            CodeEditor(text: $store.draft)

            VStack(alignment: .leading, spacing: 10) {
                if let template {
                    Label(template.note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                HStack {
                    Text(destination)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        let payload = store.draft
                        Task { await session.sendPush(payload) }
                        panel = .sent
                    } label: {
                        Label("Send Push", systemImage: "paperplane.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(validation != nil)
                    .help("Send (⌘↩)")
                }
            }
            .padding(12)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    private var validation: String? {
        if case .failure(let failure) = SimulatorPush.validate(store.draft) { return failure.message }
        return nil
    }

    private var destination: String {
        let app = session.bundleID.isEmpty ? session.appName : session.bundleID
        let state = session.status.isDisconnected ? " — app not running: a tap will launch it" : ""
        return "To \(app) on \(session.deviceName)\(state)"
    }

    // MARK: - Side panel

    private var sidePanel: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $panel) {
                ForEach(Panel.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .filterBar()

            switch panel {
            case .sent: SentList(store: store) { store.draft = $0.prettyJSON }
            case .delivered: DeliveredList(session: session)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Pieces

private struct StatusBar: View {
    let session: Session

    var body: some View {
        HStack(spacing: 14) {
            Label(session.deviceName, systemImage: "iphone")
                .font(.callout.weight(.medium))
            if let udid = session.info?.simulatorUDID {
                Text(udid.prefix(8) + "…")
                    .font(.code(.caption))
                    .foregroundStyle(.tertiary)
                    .help(udid)
            }
            Spacer()
            if let status = session.push.status {
                Badge(text: "Notifications: \(status.authorization.title)", color: color(for: status.authorization))
                if status.authorization == .authorized {
                    Badge(text: status.alertsEnabled ? "Banners on" : "Banners off", color: status.alertsEnabled ? .green : .orange)
                }
            }
            Button { session.refreshPushStatus() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh notification status")
                .disabled(session.status.isDisconnected)
        }
        .filterBar()
    }

    private func color(for authorization: PushStatus.Authorization) -> Color {
        switch authorization {
        case .authorized, .provisional, .ephemeral: .green
        case .denied: .red
        case .notDetermined, .unknown: .orange
        }
    }
}

private struct ValidationLabel: View {
    let error: String?
    let size: Int

    var body: some View {
        HStack(spacing: 10) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.readable(.orange))
            } else {
                Label("Valid", systemImage: "checkmark.circle.fill").foregroundStyle(.readable(.green))
            }
            Text("\(size.formatted()) / \(SimulatorPush.maximumPayloadSize.formatted()) bytes")
                .monospacedDigit()
                .foregroundStyle(size > SimulatorPush.maximumPayloadSize ? .red : .secondary)
                .help("APNs rejects larger payloads on real devices")
        }
        .font(.caption)
    }
}

private struct SentList: View {
    let store: PushStore
    let onLoad: (String) -> Void

    var body: some View {
        if store.sent.isEmpty {
            ContentUnavailableView("Nothing Sent Yet", systemImage: "paperplane",
                                   description: Text("Pick a template or paste your backend's payload, then press ⌘↩."))
                .frame(maxHeight: .infinity)
        } else {
            List(store.sent) { push in
                HStack(alignment: .top, spacing: 10) {
                    icon(for: push.result).frame(width: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(push.summary).font(.callout.weight(.medium)).lineLimit(1)
                        if case .failed(let message) = push.result {
                            Text(message).font(.caption).foregroundStyle(.readable(.red)).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(push.date, format: .dateTime.hour().minute().second())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") { onLoad(push.payload) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("Load this payload into the editor")
                }
                .padding(.vertical, 3)
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder private func icon(for result: SentPush.Result) -> some View {
        switch result {
        case .sending: ProgressView().controlSize(.mini)
        case .delivered: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }
}

private struct DeliveredList: View {
    let session: Session

    var body: some View {
        let status = session.push.status
        VStack(spacing: 0) {
            if let hint = hint(status) {
                Label(hint, systemImage: "lightbulb")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.lantern.opacity(0.08))
            }
            if let delivered = status?.delivered, !delivered.isEmpty {
                List(delivered) { NotificationRow(notification: $0) }
                    .listStyle(.inset)
                HStack {
                    Spacer()
                    Button("Clear Notification Center", role: .destructive) { session.clearDeliveredNotifications() }
                        .controlSize(.small)
                        .disabled(session.status.isDisconnected)
                }
                .padding(10)
            } else {
                ContentUnavailableView("Notification Center Is Empty", systemImage: "tray",
                                       description: Text("Notifications this app has shown appear here."))
            }
        }
    }

    private func hint(_ status: PushStatus?) -> String? {
        if session.status.isDisconnected { return "The app isn't running, so this list can't refresh." }
        switch status?.authorization {
        case .notDetermined?: return "The app hasn't asked for notification permission yet, so banners won't show."
        case .denied?: return "Notifications are turned off for this app in Settings."
        default: return "Pushes received while the app is in the foreground show up only if it implements willPresent."
        }
    }
}

private struct NotificationRow: View {
    let notification: DeliveredNotification
    @State private var showsPayload = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(notification.title.isEmpty ? "(no title)" : notification.title).font(.callout.weight(.semibold))
                Spacer()
                Text(notification.date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !notification.subtitle.isEmpty { Text(notification.subtitle).font(.callout) }
            if !notification.body.isEmpty { Text(notification.body).font(.callout).foregroundStyle(.secondary) }
            HStack(spacing: 6) {
                Badge(text: notification.isRemote ? "Remote" : "Local", color: notification.isRemote ? .blue : .gray)
                if !notification.categoryIdentifier.isEmpty { Badge(text: notification.categoryIdentifier, color: .purple, monospaced: true) }
                if !notification.threadIdentifier.isEmpty { Badge(text: notification.threadIdentifier, color: .teal, monospaced: true) }
                Spacer()
                if notification.userInfoJSON != nil {
                    Button(showsPayload ? "Hide payload" : "Payload") { showsPayload.toggle() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
            }
            if showsPayload, let json = notification.userInfoJSON {
                Text(JSONText(Data(json.utf8)).map(JSONHighlighter.attributedString) ?? AttributedString(json))
                    .font(.code(size: 11))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.codeBackground, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.vertical, 4)
    }
}
