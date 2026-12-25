//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import LanternKit
import SwiftUI

/// The app's response mock rules: the first enabled rule matching a request answers it
/// instead of the network. Rules belong to the bundle ID, so they apply to every launch.
struct MocksView: View {
    @Environment(Workspace.self) private var workspace
    @Bindable var session: Session
    @State private var pendingDeletion: Set<MockRule.ID> = []

    private var rules: [MockRule] { session.mocks }
    private var store: MockStore { workspace.mocks }
    private var bundleID: String { session.bundleID }
    /// Without rules deleted elsewhere (an agent, another launch of the app).
    private var selection: Set<MockRule.ID> { session.mocksView.selection.intersection(rules.map(\.id)) }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            .filters { filterContent }
            .toolbar {
                ToolbarItemGroup {
                    Button { pendingDeletion = selection } label: { Label("Delete", systemImage: "trash") }
                        .help("Delete the selected rules")
                        .disabled(selection.isEmpty)
                    Button { addRule() } label: { Label("Add Rule", systemImage: "plus") }
                        .help("Add a rule")
                }
            }
            .confirmationDialog(
                deletionTitle,
                isPresented: Binding { !pendingDeletion.isEmpty } set: { if !$0 { pendingDeletion = [] } }
            ) {
                Button("Delete", role: .destructive) {
                    store.delete(pendingDeletion, for: bundleID)
                    session.mocksView.selection.subtract(pendingDeletion)
                }
            } message: {
                Text("This can't be undone. To stop using a rule for now, untick it instead.")
            }
    }

    private var filterContent: some View {
        HStack(spacing: 12) {
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if !rules.isEmpty {
                let allOn = rules.allSatisfy(\.isEnabled)
                Button(allOn ? "Turn All Off" : "Turn All On") { store.setAllEnabled(!allOn, for: bundleID) }
                    .controlSize(.small)
            }
        }
    }

    private var summary: String {
        guard !rules.isEmpty else { return "No rules for \(bundleID)" }
        let active = rules.count(where: \.isEnabled)
        return "\(rules.count) \(rules.count == 1 ? "rule" : "rules") for \(bundleID) · \(active) on"
    }

    @ViewBuilder private var content: some View {
        if rules.isEmpty {
            ContentUnavailableView {
                Label("No Mocks", systemImage: "theatermasks")
            } description: {
                Text("A rule answers matching requests with a response of yours; the network is never asked. "
                    + "Add one here, or right-click a request in Network and choose Mock This Response…")
            } actions: {
                Button("Add Rule") { addRule() }
            }
        } else {
            List(selection: $session.mocksView.selection) {
                ForEach(rules) { rule in
                    MockRuleRow(rule: rule, store: store, bundleID: bundleID)
                        .tag(rule.id)
                }
                .onMove { source, destination in
                    store.move(from: source, to: destination, for: bundleID)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: MockRule.ID.self) { ids in
                if ids.count == 1, let id = ids.first, let rule = rules.first(where: { $0.id == id }) {
                    Button("Edit…") { workspace.editMock(rule, for: bundleID) }
                    Button("Duplicate") { store.duplicate(id, for: bundleID) }
                    Divider()
                }
                Button("Delete…", role: .destructive) { pendingDeletion = ids }
                    .disabled(ids.isEmpty)
            } primaryAction: { ids in
                if let id = ids.first, let rule = rules.first(where: { $0.id == id }) { workspace.editMock(rule, for: bundleID) }
            }
            .onDeleteCommand { pendingDeletion = selection }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = store.storageProblem {
                HStack(alignment: .firstTextBaseline) {
                    warning(problem)
                    Spacer()
                    Button("Dismiss") { store.dismissStorageProblem() }.controlSize(.small)
                }
            }
            status
        }
        .font(.caption)
        // Not fixedSize: measured at no width, the wrapped text would set the window's minimum height.
        .lineLimit(4)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background)
        .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder private var status: some View {
        if let error = session.mocksError {
            warning(error)
        } else if !session.supportsMocks {
            warning("This app's Lantern SDK is too old for mocks. Update the package to 0.5 or later.")
        } else if session.status.isDisconnected {
            Text("The app isn't connected. It gets these rules the next time it is.").foregroundStyle(.secondary)
        } else {
            Text("""
                The first match wins; drag to reorder. Applies to URLSession.shared, sessions passed to Lantern.instrument, \
                and every session with interceptsAllSessions (on by default without the SDK).
                """)
                .foregroundStyle(.secondary)
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.readable(.orange))
            .textSelection(.enabled)
    }

    private var deletionTitle: String {
        let chosen = rules.filter { pendingDeletion.contains($0.id) }
        return chosen.count == 1 ? "Delete “\(chosen[0].title)”?" : "Delete \(chosen.count) rules?"
    }

    private func addRule() {
        workspace.editMock(MockRule(urlPattern: "https://"), for: bundleID)
    }
}

private struct MockRuleRow: View {
    let rule: MockRule
    let store: MockStore
    let bundleID: String

    var body: some View {
        HStack(spacing: 10) {
            // Not a stored closure handed to `Binding(set:)`: Swift 6.3's compiler (Xcode 26)
            // crashes emitting the @isolated(any) thunk for one.
            Toggle("Enabled", isOn: Binding(
                get: { rule.isEnabled },
                set: { [store, bundleID, id = rule.id] isOn in store.setEnabled(isOn, rule: id, for: bundleID) }
            ))
                .labelsHidden()
                .toggleStyle(.checkbox)
            // A column of its own, so every rule's name and URL start at the same edge.
            MethodBadge(method: rule.method ?? "ANY")
                .frame(width: 60, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if !rule.name.isEmpty {
                    Text(rule.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                Text(rule.urlPattern)
                    .font(.code(size: 12))
                    .foregroundStyle(rule.name.isEmpty ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if rule.delay > 0 {
                Label(Format.duration(rule.delay), systemImage: "tortoise")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(Format.compactBytes(rule.body.count))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Badge(text: String(rule.statusCode), color: MockRule.color(forStatus: rule.statusCode), monospaced: true)
        }
        .opacity(rule.isEnabled ? 1 : 0.5)
        .padding(.vertical, 3)
        // The whole row's width; by default it starts at whichever text SwiftUI finds first.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }
}

// MARK: - Editor

struct MockEditorView: View {
    @State private var rule: MockRule
    let isNew: Bool
    let onSave: (MockRule) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var headersText: String
    @State private var bodyText: String
    /// The body isn't text (an image, say): it's kept byte for byte unless replaced.
    @State private var keepsBinaryBody: Bool

    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
    private static let commonStatuses = [200, 201, 204, 301, 304, 400, 401, 403, 404, 409, 422, 429, 500, 502, 503]

    init(rule: MockRule, isNew: Bool, onSave: @escaping (MockRule) -> Void) {
        _rule = State(initialValue: rule)
        self.isNew = isNew
        self.onSave = onSave
        _headersText = State(initialValue: rule.headers.map { "\($0.name): \($0.value)" }.joined(separator: "\n"))
        let text = String(data: rule.body, encoding: .utf8)
        _bodyText = State(initialValue: text ?? "")
        _keepsBinaryBody = State(initialValue: text == nil && !rule.body.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Request") {
                    TextField("Name", text: $rule.name, prompt: Text("Optional, e.g. Empty cart"))
                        .multilineTextAlignment(.leading)
                    Picker("Method", selection: $rule.method) {
                        Text("Any").tag(String?.none)
                        Divider()
                        ForEach(Self.methods, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    // Under its label and full width, like Headers: patterns are long.
                    VStack(alignment: .leading, spacing: 8) {
                        Text("URL")
                        TextField("URL", text: $rule.urlPattern, prompt: Text("https://api.example.com/users/*"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.code(.body))
                            .multilineTextAlignment(.leading)
                    }
                    Text("`*` matches anything. Without a `?` in the pattern the query string is ignored.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Response") {
                    // Value controls on the form's trailing column, like Name, Method and URL above.
                    LabeledContent("Status") {
                        TextField("Status", value: $rule.statusCode, format: .number.grouping(.never))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                        Menu {
                            ForEach(Self.commonStatuses, id: \.self) { code in
                                Button("\(code) \(MockRule.reason(forStatus: code))") {
                                    rule.statusCode = code
                                }
                            }
                        } label: {
                            Text(MockRule.reason(forStatus: rule.statusCode))
                        }
                        .fixedSize()
                    }
                    LabeledContent("Delay") {
                        TextField("Delay", value: $rule.delay, format: .seconds)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                        Text("seconds").foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Headers")
                        CodeEditor(text: $headersText, highlightsJSON: false)
                            .frame(height: 64)
                            .editorFrame()
                    }
                }
                Section {
                    bodyEditor
                } header: {
                    HStack {
                        Text("Body")
                        Spacer()
                        bodyStatus
                        if !keepsBinaryBody {
                            Button("Format JSON") { bodyText = JSONText.formatted(bodyText) }
                                .controlSize(.small)
                                .disabled(!isJSON)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if !MockRule.validStatusCodes.contains(rule.statusCode) {
                    Label("Status must be 100–599.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.readable(.orange)).font(.caption)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Rule" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .padding(14)
        }
        .frame(width: 640, height: 680)
    }

    @ViewBuilder private var bodyEditor: some View {
        if keepsBinaryBody {
            HStack {
                Label("Binary body, \(Format.bytes(rule.body.count)), kept as recorded.", systemImage: "doc.zipper")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Replace with Text") {
                    keepsBinaryBody = false
                    bodyText = ""
                }
            }
        } else {
            CodeEditor(text: $bodyText)
                .frame(minHeight: 200)
                .editorFrame()
        }
    }

    @ViewBuilder private var bodyStatus: some View {
        if !keepsBinaryBody, !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if isJSON {
                Label("Valid JSON", systemImage: "checkmark.circle.fill").foregroundStyle(.readable(.green)).font(.caption)
            } else if hasCurlyQuotes {
                Button("Fix Curly Quotes", systemImage: "quote.opening", action: straightenQuotes)
                    .controlSize(.small)
                    .help("The body has “typographic” quotes, which JSON doesn't accept. Replace them with straight ones.")
            } else if declaresJSON {
                Label("Not valid JSON", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.readable(.orange)).font(.caption)
            }
        }
    }

    private var headers: [HTTPHeader] {
        headersText.split(whereSeparator: \.isNewline).compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : HTTPHeader(name: name, value: value)
        }
    }

    private var isJSON: Bool {
        (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8), options: .fragmentsAllowed)) != nil
    }

    /// Pasted from a chat or a note, JSON often arrives with typographic quotes.
    private var hasCurlyQuotes: Bool {
        bodyText.contains { "“”„‘’".contains($0) }
    }

    private func straightenQuotes() {
        bodyText = bodyText
            .replacingOccurrences(of: "[“”„]", with: "\"", options: .regularExpression)
            .replacingOccurrences(of: "[‘’]", with: "'", options: .regularExpression)
    }

    private var declaresJSON: Bool {
        headers[name: "Content-Type"]?.localizedCaseInsensitiveContains("json") ?? false
    }

    private var canSave: Bool { rule.validationProblem == nil }

    private func save() {
        var saved = rule
        saved.headers = headers
        if !keepsBinaryBody {
            saved.body = Data(bodyText.utf8)
        }
        onSave(saved.normalized())
        dismiss()
    }
}

extension MockRule {
    /// The usual reason phrase: Foundation's names read oddly ("No Error" for 200).
    static func reason(forStatus code: Int) -> String {
        let common = [200: "OK", 201: "Created", 204: "No Content", 301: "Moved Permanently", 304: "Not Modified",
                      400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 409: "Conflict",
                      422: "Unprocessable Content", 429: "Too Many Requests", 500: "Internal Server Error",
                      502: "Bad Gateway", 503: "Service Unavailable"]
        return common[code] ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }

    static func color(forStatus code: Int) -> Color {
        switch code {
        case 200..<300: .green
        case 300..<400: .blue
        case 400..<500: .orange
        default: .red
        }
    }
}

private extension View {
    /// A text editor's edge: a hairline around the full-width field, like a system text field,
    /// rather than a grey well around a white one.
    func editorFrame() -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return clipShape(shape).overlay(shape.strokeBorder(Color.hairline, lineWidth: 1))
    }
}
