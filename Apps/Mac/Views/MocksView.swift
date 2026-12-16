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
    let session: Session
    /// Opens the editor on this rule right away ("Mock This Response…").
    var initialDraft: MockRule?

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<MockRule.ID> = []
    @State private var editing: MockRule?

    private var rules: [MockRule] { session.mocks }
    private var store: MockStore? { session.mockStore }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(20)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 720, height: 520)
        .sheet(item: $editing) { rule in
            MockEditorView(rule: rule, isNew: !rules.contains { $0.id == rule.id }) { saved in
                store?.save(saved, for: session.bundleID)
                selection = [saved.id]
            }
        }
        .onAppear {
            if let initialDraft { editing = initialDraft }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "theatermasks")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.purple)
                .frame(width: 40, height: 40)
                .background(.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("Response Mocks").font(.title2.weight(.semibold))
                Text("Requests that match a rule get its response; the network is never asked. The first match wins.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(session.bundleID)
                .font(.code(.caption))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var content: some View {
        if rules.isEmpty {
            ContentUnavailableView {
                Label("No Mocks", systemImage: "theatermasks")
            } description: {
                Text("Add a rule, or right-click a request in the list and choose Mock This Response…")
            } actions: {
                Button("Add Rule") { editing = MockRule(urlPattern: "https://") }
            }
        } else {
            List(selection: $selection) {
                ForEach(rules) { rule in
                    MockRuleRow(rule: rule, store: store, bundleID: session.bundleID)
                    .tag(rule.id)
                }
                .onMove { source, destination in
                    store?.move(from: source, to: destination, for: session.bundleID)
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: MockRule.ID.self) { ids in
                if ids.count == 1, let id = ids.first, let rule = rules.first(where: { $0.id == id }) {
                    Button("Edit…") { editing = rule }
                    Button("Duplicate") { store?.duplicate(id, for: session.bundleID) }
                    Divider()
                }
                Button("Delete", role: .destructive) { store?.delete(ids, for: session.bundleID) }
                    .disabled(ids.isEmpty)
            } primaryAction: { ids in
                if let id = ids.first, let rule = rules.first(where: { $0.id == id }) { editing = rule }
            }
            .onDeleteCommand { store?.delete(selection, for: session.bundleID) }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { editing = MockRule(urlPattern: "https://") } label: { Image(systemName: "plus") }
                .help("Add a rule")
            Button { store?.delete(selection, for: session.bundleID) } label: { Image(systemName: "minus") }
                .disabled(selection.isEmpty)
                .help("Delete the selected rules")
            if !rules.isEmpty {
                let allOn = rules.allSatisfy(\.isEnabled)
                Button(allOn ? "Turn All Off" : "Turn All On") {
                    store?.setAllEnabled(!allOn, for: session.bundleID)
                }
            }
            status
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var status: some View {
        if let error = session.mocksError {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(3)
        } else if !session.supportsMocks {
            Label("This app's Lantern SDK is too old for mocks. Update the package to 0.5 or later.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        } else if session.status.isDisconnected {
            Text("Saved. They're sent the next time the app connects.").foregroundStyle(.secondary)
        } else {
            Text("""
                Applies to URLSession.shared, sessions passed to Lantern.instrument, and every session \
                with interceptsAllSessions (on by default without the SDK).
                """)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
    }
}

private struct MockRuleRow: View {
    let rule: MockRule
    let store: MockStore?
    let bundleID: String

    var body: some View {
        HStack(spacing: 10) {
            // Not a stored closure handed to `Binding(set:)`: Swift 6.3's compiler (Xcode 26)
            // crashes emitting the @isolated(any) thunk for one.
            Toggle("Enabled", isOn: Binding(
                get: { rule.isEnabled },
                set: { [store, bundleID, id = rule.id] isOn in store?.setEnabled(isOn, rule: id, for: bundleID) }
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
                    // The label stays in the form's font; only the pattern is code.
                    LabeledContent("URL") {
                        TextField("URL", text: $rule.urlPattern, prompt: Text("https://api.example.com/users/*"))
                            .labelsHidden()
                            .font(.code(.body))
                            // Leading: a long pattern keeps its scheme and host in view.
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
                        TextField("Delay", value: $rule.delay, format: .number.precision(.fractionLength(0...2)))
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
                            Button("Format JSON") { bodyText = Self.prettyIfJSON(bodyText) }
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
                    Label("Status must be 100–599.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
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
                Label("Valid JSON", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            } else if hasCurlyQuotes {
                Button("Fix Curly Quotes", systemImage: "quote.opening", action: straightenQuotes)
                    .controlSize(.small)
                    .help("The body has “typographic” quotes, which JSON doesn't accept. Replace them with straight ones.")
            } else if declaresJSON {
                Label("Not valid JSON", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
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

    /// Pretty-prints JSON text and leaves anything else exactly as it was.
    static func prettyIfJSON(_ text: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return text }
        return String(decoding: data, as: UTF8.self)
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
