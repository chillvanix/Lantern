//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
import LanternKit
import SwiftUI

struct PushView: View {
    enum Panel: CaseIterable, Identifiable {
        case sent, delivered
        var id: Self { self }

        func title(on platform: Platform) -> String {
            switch self {
            case .sent: "Sent"
            case .delivered: platform == .android ? "Notification Shade" : "Notification Center"
            }
        }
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
                Label("Simulator and Android Only, for Now", systemImage: "bell.slash")
            } description: {
                Text("""
                    Lantern sends pushes to apps running in a Simulator, through the real system path, and to \
                    Android apps, which deliver them themselves. Physical iOS devices need an APNs key and are on the roadmap.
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
                    ForEach(PushTemplate.all(for: store.format)) { template in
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
                ValidationLabel(error: validation, size: store.draft.utf8.count, format: store.format)
            }
            .controlSize(.small)
            .filterBar()

            CodeEditor(text: $store.draft)

            VStack(alignment: .leading, spacing: 10) {
                if let template {
                    Label(template.note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(destination)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        session.sendPush(store.draft)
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
        if case .failure(let problem) = store.format.validate(store.draft) { return problem.message }
        return nil
    }

    private var destination: String {
        let app = session.bundleID.isEmpty ? session.appName : session.bundleID
        let state: String = switch (session.status.isDisconnected, session.pushRoute) {
        case (false, _): ""
        case (true, .app?): " — app not running: open it to deliver"
        case (true, _): " — app not running: a tap will launch it"
        }
        return "To \(app) on \(session.deviceName)\(state)"
    }

    // MARK: - Side panel

    private var sidePanel: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $panel) {
                ForEach(Panel.allCases) { Text($0.title(on: session.platform)).tag($0) }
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
            Label(session.deviceName, systemImage: session.info?.deviceSymbol ?? "iphone")
                .font(.callout.weight(.medium))
            if let udid = session.info?.simulatorUDID {
                Text(udid.prefix(8) + "…")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .help(udid)
            }
            Spacer()
            if let status = session.push.status {
                Badge(text: "Notifications: \(status.authorization.title)", color: color(for: status.authorization))
                if let permission = status.notificationPermission {
                    Badge(text: "POST_NOTIFICATIONS: \(permission.title)", color: color(for: permission))
                        .help("Android's runtime permission for showing notifications")
                } else if status.authorization == .authorized {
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

    private func color(for permission: NotificationPermission) -> Color {
        switch permission {
        case .granted, .notRequired: .green
        case .deniedCanAskAgain: .orange
        case .notGranted: .red
        }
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
    let format: PushPayloadFormat

    var body: some View {
        HStack(spacing: 10) {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                Label("Valid", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text("\(size.formatted()) / \(PushPayloadFormat.maximumPayloadSize.formatted()) bytes")
                .monospacedDigit()
                .foregroundStyle(size > PushPayloadFormat.maximumPayloadSize ? .red : .secondary)
                .help(format == .fcm ? "FCM rejects larger messages" : "APNs rejects larger payloads on real devices")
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
        } else {
            List(store.sent) { push in
                HStack(alignment: .top, spacing: 10) {
                    icon(for: push.result).frame(width: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(push.summary).font(.callout.weight(.medium)).lineLimit(1)
                        switch push.result {
                        case .failed(let message):
                            Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        case .delivered(let detail?):
                            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        case .delivered(nil), .sending:
                            EmptyView()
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
                    Button(session.isAndroid ? "Clear Notifications" : "Clear Notification Center", role: .destructive) {
                        session.clearDeliveredNotifications()
                    }
                        .controlSize(.small)
                        .disabled(session.status.isDisconnected)
                }
                .padding(10)
            } else {
                ContentUnavailableView(session.isAndroid ? "No Notifications" : "Notification Center Is Empty", systemImage: "tray",
                                       description: Text("Notifications this app has shown appear here."))
            }
        }
    }

    private func hint(_ status: PushStatus?) -> String? {
        if session.status.isDisconnected { return "The app isn't running, so this list can't refresh." }
        if session.isAndroid { return androidHint(status) }
        switch status?.authorization {
        case .notDetermined?: return "The app hasn't asked for notification permission yet, so banners won't show."
        case .denied?: return "Notifications are turned off for this app in Settings."
        default: return "Pushes received while the app is in the foreground show up only if it implements willPresent."
        }
    }

    /// The permission states of docs/protocol.md §10.5, and what each means for a push.
    private func androidHint(_ status: PushStatus?) -> String? {
        switch status?.notificationPermission {
        case .notGranted?:
            return "The app doesn't hold POST_NOTIFICATIONS (never asked, or refused for good), so nothing can be shown."
        case .deniedCanAskAgain?:
            return "The user refused POST_NOTIFICATIONS once; the app can ask again."
        default:
            if status?.authorization == .denied { return "Notifications are turned off for this app in Settings." }
            return "A FirebaseMessagingService decides what to show; without one, Lantern shows the notification for the app."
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
                if let channel = notification.channelID {
                    Badge(text: channel, color: .green, monospaced: true).help("Notification channel")
                }
                Spacer()
                if notification.userInfoJSON != nil {
                    Button(showsPayload ? "Hide payload" : "Payload") { showsPayload.toggle() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
            }
            if showsPayload, let json = notification.userInfoJSON {
                Text(JSONHighlighter.highlight(Data(json.utf8)))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.codeBackground, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.vertical, 4)
    }
}

/// Plain-text code editor with every "smart" substitution off — curly quotes break JSON.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    /// Off for text that isn't JSON (HTTP headers), which the colouring would only garble.
    var highlightsJSON = true

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 10, height: 12)
        textView.backgroundColor = .textBackgroundColor
        textView.string = text
        textView.delegate = context.coordinator
        if highlightsJSON { JSONSyntax.highlight(textView.textStorage) }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        if highlightsJSON { JSONSyntax.highlight(textView.textStorage) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, highlightsJSON: highlightsJSON) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let text: Binding<String>
        let highlightsJSON: Bool
        init(text: Binding<String>, highlightsJSON: Bool) {
            self.text = text
            self.highlightsJSON = highlightsJSON
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if highlightsJSON { JSONSyntax.highlight(textView.textStorage) }
            text.wrappedValue = textView.string
        }
    }
}

/// Colours JSON in place inside an editable text view: keys, strings, numbers, literals.
/// Only foreground colours change, so typing, selection and undo are unaffected.
enum JSONSyntax {
    static func highlight(_ storage: NSTextStorage?) {
        guard let storage else { return }
        let text = storage.string as NSString
        let whole = NSRange(location: 0, length: text.length)
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: whole)
        var index = 0
        var stack: [unichar] = []
        var expectingKey = false
        while index < text.length {
            let char = text.character(at: index)
            switch char {
            case 0x7B, 0x5B: // { [
                stack.append(char)
                expectingKey = char == 0x7B
                paint(storage, NSRange(location: index, length: 1), .tertiaryLabelColor)
                index += 1
            case 0x7D, 0x5D: // } ]
                _ = stack.popLast()
                paint(storage, NSRange(location: index, length: 1), .tertiaryLabelColor)
                index += 1
            case 0x2C: // ,
                expectingKey = stack.last == 0x7B
                index += 1
            case 0x3A: // :
                expectingKey = false
                paint(storage, NSRange(location: index, length: 1), .tertiaryLabelColor)
                index += 1
            case 0x22: // "
                var end = index + 1
                while end < text.length, text.character(at: end) != 0x22 {
                    end += text.character(at: end) == 0x5C ? 2 : 1
                }
                let range = NSRange(location: index, length: min(end + 1, text.length) - index)
                paint(storage, range, expectingKey ? .systemPurple : .systemRed)
                index = range.upperBound
            case 0x2D, 0x30...0x39, 0x74, 0x66, 0x6E: // - digits t f n
                var end = index
                while end < text.length, !delimiters.contains(text.character(at: end)) { end += 1 }
                let range = NSRange(location: index, length: max(end - index, 1))
                let isLiteral = char == 0x74 || char == 0x66 || char == 0x6E
                paint(storage, range, isLiteral ? .systemPink : .systemBlue)
                index = range.upperBound
            default:
                index += 1
            }
        }
        storage.endEditing()
    }

    private static let delimiters: Set<unichar> = [0x2C, 0x7D, 0x5D, 0x3A, 0x20, 0x0A, 0x0D, 0x09]

    private static func paint(_ storage: NSTextStorage, _ range: NSRange, _ color: NSColor) {
        storage.addAttribute(.foregroundColor, value: color, range: range)
    }
}
