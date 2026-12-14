//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit
import SwiftUI

struct DefaultsView: View {
    let session: Session

    @State private var query = ""
    @State private var selection: DefaultsEntry.ID?
    @State private var sortOrder = [KeyPathComparator(\DefaultsEntry.key)]
    @State private var isAdding = false
    @State private var keyPendingDeletion: String?
    #if DEBUG
    @Environment(\.snapshotSelectsFirstRow) private var snapshotSelectsFirstRow
    #endif

    private var store: DefaultsStore { session.defaults }

    private var rows: [DefaultsEntry] {
        let filtered = query.isEmpty ? store.entries : store.entries.filter {
            $0.key.localizedCaseInsensitiveContains(query) || $0.value.summary.localizedCaseInsensitiveContains(query)
        }
        return filtered.sorted(using: sortOrder)
    }

    private var selectedEntry: DefaultsEntry? {
        store.entries.first { $0.key == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Key", value: \.key) { entry in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.lantern)
                            .frame(width: 6, height: 6)
                            .opacity(store.recentlyChanged.contains(entry.key) ? 1 : 0)
                            .animation(.easeOut(duration: 0.6), value: store.recentlyChanged)
                        Text(entry.key)
                            .font(.system(.body, design: .monospaced))
                    }
                }
                .width(min: 120, ideal: 280)

                TableColumn("Type", value: \.kindTitle) { entry in
                    Badge(text: entry.value.kind.title, color: entry.value.kind.color)
                }
                .width(min: 64, ideal: 86, max: 110)

                TableColumn("Value") { entry in
                    ValueCell(entry: entry) { session.setDefault(entry.key, to: $0) }
                }
                .width(min: 100, ideal: 360)
            }
            .contextMenu(forSelectionType: DefaultsEntry.ID.self) { keys in
                if let key = keys.first, let entry = store.entries.first(where: { $0.key == key }) {
                    Button("Copy Key") { Pasteboard.copy(entry.key) }
                    Button("Copy Value") { Pasteboard.copy(entry.value.copyText) }
                    Divider()
                    Button("Delete…", role: .destructive) { keyPendingDeletion = entry.key }
                }
            }
            .onDeleteCommand { keyPendingDeletion = selection }
            .overlay { emptyState }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Filter keys and values")
        #if DEBUG
        .task { if snapshotSelectsFirstRow { selection = "cart.items" } }
        #endif
        .toolbar {
            ToolbarItem {
                Button { isAdding = true } label: { Label("Add Key", systemImage: "plus") }
                    .help("Add a key")
            }
        }
        .inspector(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
            Group {
                if let entry = selectedEntry {
                    DefaultsInspector(entry: entry, session: session) { keyPendingDeletion = entry.key }
                        .id(entry)
                } else {
                    ContentUnavailableView("Key Removed", systemImage: "key.slash")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .inspectorColumnWidth(min: 300, ideal: 360, max: 560)
        }
        .sheet(isPresented: $isAdding) {
            AddDefaultSheet(
                existingKeys: Set(store.entries.map(\.key)),
                kinds: PlistValue.Kind.creatable(on: session.info?.platform, suite: store.suite),
                platform: session.info?.platform
            ) { session.setDefault($0, to: $1) }
        }
        .alert(
            "Couldn't Change the Value",
            isPresented: Binding(get: { store.writeError != nil }, set: { if !$0 { store.writeError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.writeError ?? "")
        }
        .confirmationDialog(
            "Delete “\(keyPendingDeletion ?? "")”?",
            isPresented: Binding(get: { keyPendingDeletion != nil }, set: { if !$0 { keyPendingDeletion = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let key = keyPendingDeletion { session.removeDefault(key) }
                if selection == keyPendingDeletion { selection = nil }
            }
        } message: {
            Text("The key is removed from the app's defaults immediately.")
        }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("Suite", selection: Binding(get: { store.suite }, set: { session.selectSuite($0) })) {
                    Text("Standard").tag(String?.none)
                    if !store.availableSuites.isEmpty {
                        Divider()
                        ForEach(store.availableSuites, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(store.suite ?? "Standard", systemImage: "tray.full")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Text("\(rows.count) of \(store.entries.count) keys")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if let updated = store.lastUpdated {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    Text("Live · updated \(updated, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .filterBar()
    }

    @ViewBuilder private var emptyState: some View {
        if !store.hasLoaded {
            ProgressView("Loading defaults…")
        } else if store.entries.isEmpty {
            ContentUnavailableView("No Values", systemImage: "tray", description: Text("This suite is empty. Add a key with ＋."))
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: query)
        }
    }
}

/// Inline value: booleans get a switch, everything else a one-line summary.
private struct ValueCell: View {
    let entry: DefaultsEntry
    let onSet: (PlistValue) -> Void

    var body: some View {
        if case .bool(let value) = entry.value {
            Toggle(isOn: Binding(get: { value }, set: { onSet(.bool($0)) })) {
                Text(value ? "true" : "false").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
        } else {
            Text(entry.value.displayText)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(entry.value.isContainer ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: - Inspector

private struct DefaultsInspector: View {
    let entry: DefaultsEntry
    let session: Session
    let onDelete: () -> Void

    @State private var draft = ""
    @State private var draftDate = Date.now

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Badge(text: entry.value.kind.title, color: entry.value.kind.color)
                Text(entry.key)
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                Text(entry.value.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            editor
            Divider()
            HStack {
                CopyButton(text: { entry.value.copyText }, label: "Copy Value")
                Spacer()
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
            }
            .controlSize(.small)
            .padding(12)
        }
        .onAppear(perform: resetDraft)
    }

    @ViewBuilder private var editor: some View {
        switch entry.value {
        case .bool(let value):
            Form {
                Toggle("Value", isOn: Binding(get: { value }, set: { session.setDefault(entry.key, to: .bool($0)) }))
                    .toggleStyle(.switch)
            }
            .formStyle(.grouped)
            .frame(maxHeight: .infinity, alignment: .top)
        case .stringSet(let strings) where !PlistValue.isEditableAsLines(strings):
            // Editing one string per line would silently drop the empty or multi-line ones.
            VStack(alignment: .leading, spacing: 10) {
                Label(
                    "Read-only here: this set holds an empty string or a string with a line break, which one-per-line editing can't keep.",
                    systemImage: "info.circle"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ContainerInspector(value: entry.value)
            }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
        case .string, .integer, .double, .long, .float, .stringSet:
            VStack(alignment: .leading, spacing: 10) {
                TextField(entry.value.kind == .stringSet ? "One string per line" : "Value", text: $draft, axis: .vertical)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(3...12)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                if parsedDraft == nil {
                    Label(PlistValue.invalidInputMessage(for: entry.value.kind, on: session.info?.platform), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    Button("Revert", action: resetDraft).disabled(!isDirty)
                    Spacer()
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!isDirty || parsedDraft == nil)
                }
            }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
        case .date:
            VStack(alignment: .leading, spacing: 12) {
                DatePicker("Value", selection: $draftDate)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                HStack {
                    Button("Now") { draftDate = .now }
                    Spacer()
                    Button("Save") { session.setDefault(entry.key, to: .date(draftDate)) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s", modifiers: .command)
                }
            }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
        case .data(let data):
            DataPreview(data: data)
        case .array, .dictionary:
            ContainerInspector(value: entry.value)
        }
    }

    private var parsedDraft: PlistValue? { PlistValue.parse(draft, as: entry.value.kind, on: session.info?.platform) }
    private var isDirty: Bool { parsedDraft != entry.value }

    private func resetDraft() {
        switch entry.value {
        case .string(let value): draft = value
        case .integer(let value): draft = String(value)
        case .double(let value): draft = String(value)
        case .long(let value): draft = String(value)
        case .float(let value): draft = String(value)
        case .stringSet(let values): draft = values.sorted().joined(separator: "\n")
        case .date(let value): draftDate = value
        default: break
        }
    }

    private func save() {
        guard let value = parsedDraft, isDirty else { return }
        session.setDefault(entry.key, to: value)
    }
}

// MARK: - Add

private struct AddDefaultSheet: View {
    let existingKeys: Set<String>
    /// What the app's platform and the selected suite can store; see `PlistValue.Kind.creatable(on:suite:)`.
    let kinds: [PlistValue.Kind]
    let platform: Platform?
    let onAdd: (String, PlistValue) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var kind: PlistValue.Kind = .string
    @State private var text = ""
    @State private var bool = true
    @State private var date = Date.now

    private var value: PlistValue? {
        switch kind {
        case .bool: .bool(bool)
        case .date: .date(date)
        default: PlistValue.parse(text, as: kind, on: platform)
        }
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New Key")
                .font(.title3.weight(.semibold))
                .padding([.horizontal, .top], 20)
            Form {
                TextField("Key", text: $key, prompt: Text("settings.newFlag"))
                    .font(.system(.body, design: .monospaced))
                if existingKeys.contains(trimmedKey) {
                    Text("A key with this name exists; adding will overwrite it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Picker("Type", selection: $kind) {
                    ForEach(kinds, id: \.self) { Text($0.title).tag($0) }
                }
                switch kind {
                case .bool: Toggle("Value", isOn: $bool)
                case .date: DatePicker("Value", selection: $date)
                case .stringSet:
                    TextField("Value", text: $text, prompt: Text("One string per line"), axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(3...8)
                default: TextField("Value", text: $text).font(.system(.body, design: .monospaced))
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    if let value { onAdd(trimmedKey, value) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedKey.isEmpty || value == nil)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
    }
}

/// Arrays and dictionaries: readable JSON by default, an expandable tree on demand.
private struct ContainerInspector: View {
    enum Mode: String, CaseIterable, Identifiable {
        case json = "JSON", tree = "Tree"
        var id: Self { self }
    }

    let value: PlistValue
    @State private var mode = Mode.json

    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .padding(12)
            Divider()
            switch mode {
            case .json: CodeBlock(JSONHighlighter.highlight(Data(value.prettyJSON.utf8)))
            case .tree: PlistOutline(value: value)
            }
        }
    }
}
