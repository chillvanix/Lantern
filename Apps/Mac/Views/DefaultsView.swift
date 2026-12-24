//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit
import SwiftUI

struct DefaultsView: View {
    @Bindable var session: Session

    @State private var isAdding = false
    @State private var keyPendingDeletion: String?
    #if DEBUG
    @Environment(\.snapshotSelectsFirstRow) private var snapshotSelectsFirstRow
    #endif

    private var store: DefaultsStore { session.defaults }
    private var query: String { session.defaultsView.query }
    private var selection: DefaultsEntry.ID? { session.defaultsView.selection }
    /// Values stay readable after the app is gone, but there's nothing left to change.
    private var isReadOnly: Bool { session.status.isDisconnected }

    private var rows: [DefaultsEntry] {
        let filtered = query.isEmpty ? store.entries : store.entries.filter {
            $0.key.localizedCaseInsensitiveContains(query) || $0.value.summary.localizedCaseInsensitiveContains(query)
        }
        return filtered.sorted(using: session.defaultsView.sortOrder)
    }

    private var selectedEntry: DefaultsEntry? {
        store.entries.first { $0.key == selection }
    }

    var body: some View {
        Table(rows, selection: $session.defaultsView.selection, sortOrder: $session.defaultsView.sortOrder) {
            TableColumn("Key", value: \.key) { entry in
                // The changed-key dot sits in the margin, so keys line up with the column header.
                Text(entry.key)
                    .font(.code(.body))
                    .overlay(alignment: .leading) {
                        Circle()
                            .fill(Color.lantern)
                            .frame(width: 6, height: 6)
                            .offset(x: -10)
                            .opacity(store.recentlyChanged.contains(entry.key) ? 1 : 0)
                            .animation(.easeOut(duration: 0.6), value: store.recentlyChanged)
                    }
            }
            .width(min: 120, ideal: 280)

            TableColumn("Type", value: \.kindTitle) { entry in
                Badge(text: entry.value.kind.title, color: entry.value.kind.color)
            }
            .width(min: 64, ideal: 86, max: 110)

            TableColumn("Value") { entry in
                ValueCell(entry: entry) { session.setDefault(entry.key, to: $0) }
                    .disabled(isReadOnly)
            }
            .width(min: 100, ideal: 360)
        }
        // Rows added while the table is on screen get this height instead of being measured;
        // it matches the measured rows, so a key the app adds lines up with the rest.
        .environment(\.defaultMinListRowHeight, 25)
        .contextMenu(forSelectionType: DefaultsEntry.ID.self) { keys in
            if let key = keys.first, let entry = store.entries.first(where: { $0.key == key }) {
                Button("Copy Key") { Pasteboard.copy(entry.key) }
                Button("Copy Value") { Pasteboard.copy(entry.value.copyText) }
                Divider()
                Button("Delete…", role: .destructive) { keyPendingDeletion = entry.key }
                    .disabled(isReadOnly)
            }
        }
        .onDeleteCommand { if !isReadOnly { keyPendingDeletion = selection } }
        .overlay { emptyState }
        .filters { filterContent }
        .searchable(text: $session.defaultsView.query, placement: .toolbar, prompt: "Filter keys and values")
        #if DEBUG
        .task { if snapshotSelectsFirstRow { session.defaultsView.selection = "cart.items" } }
        #endif
        .toolbar {
            ToolbarItem {
                Button { isAdding = true } label: { Label("Add Key", systemImage: "plus") }
                    .help("Add a key")
                    .disabled(isReadOnly)
            }
        }
        .inspector(isPresented: Binding(get: { selection != nil }, set: { if !$0 { session.defaultsView.selection = nil } })) {
            Group {
                if let entry = selectedEntry {
                    DefaultsInspector(entry: entry, session: session) { keyPendingDeletion = entry.key }
                        .id(entry.key)
                } else {
                    ContentUnavailableView("Key Removed", systemImage: "key.slash")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .inspectorColumnWidth(min: 300, ideal: 360, max: 560)
        }
        .sheet(isPresented: $isAdding) {
            AddDefaultSheet(existingKeys: Set(store.entries.map(\.key))) { session.setDefault($0, to: $1) }
        }
        .confirmationDialog(
            "Delete “\(keyPendingDeletion ?? "")”?",
            isPresented: Binding(get: { keyPendingDeletion != nil }, set: { if !$0 { keyPendingDeletion = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let key = keyPendingDeletion { session.removeDefault(key) }
                if selection == keyPendingDeletion { session.defaultsView.selection = nil }
            }
        } message: {
            Text("The key is removed from the app's defaults immediately.")
        }
    }

    private var filterContent: some View {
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
            .disabled(isReadOnly)

            Text("\(rows.count) of \(store.entries.count) keys")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if let updated = store.lastUpdated {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    Text("\(isReadOnly ? "Not connected" : "Live") · updated \(updated, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !store.hasLoaded, isReadOnly {
            ContentUnavailableView("Not Connected", systemImage: "cable.connector.slash",
                                   description: Text("The app disconnected before it sent this suite."))
        } else if !store.hasLoaded {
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
                Text(value ? "true" : "false").font(.code(.body)).foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
        } else {
            Text(entry.value.displayText)
                .font(.code(.body))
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
                    .font(.code(.title3, weight: .semibold))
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
                .disabled(isReadOnly)
            }
            .controlSize(.small)
            .padding(12)
        }
        .onAppear(perform: resetDraft)
        // The app changed the value: show the new one, unless there's an edit it would wipe.
        .onChange(of: entry.value) { old, new in
            if old.kind != new.kind || !isDirty(comparedTo: old) { resetDraft() }
        }
    }

    private var isReadOnly: Bool { session.status.isDisconnected }

    @ViewBuilder private var editor: some View {
        switch entry.value {
        case .bool(let value):
            Form {
                Toggle("Value", isOn: Binding(get: { value }, set: { session.setDefault(entry.key, to: .bool($0)) }))
                    .toggleStyle(.switch)
            }
            .formStyle(.grouped)
            .frame(maxHeight: .infinity, alignment: .top)
            .disabled(isReadOnly)
        case .string, .integer, .double:
            VStack(alignment: .leading, spacing: 10) {
                TextField("Value", text: $draft, axis: .vertical)
                    .font(.code(.body))
                    .lineLimit(3...12)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                if parsedDraft == nil {
                    Label("Not a valid \(entry.value.kind.title.lowercased())", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.readable(.orange))
                }
                HStack {
                    Button("Revert", action: resetDraft).disabled(!isDirty(comparedTo: entry.value))
                    Spacer()
                    Button("Save", action: save)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(isReadOnly || !isDirty(comparedTo: entry.value) || parsedDraft == nil)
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
                        .disabled(isReadOnly)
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

    private var parsedDraft: PlistValue? { PlistValue.parse(draft, as: entry.value.kind) }

    private func isDirty(comparedTo value: PlistValue) -> Bool {
        if case .date(let date) = value { return draftDate != date }
        return PlistValue.parse(draft, as: value.kind) != value
    }

    private func resetDraft() {
        switch entry.value {
        case .string(let value): draft = value
        case .integer(let value): draft = String(value)
        case .double(let value): draft = String(value)
        case .date(let value): draftDate = value
        default: break
        }
    }

    private func save() {
        guard let value = parsedDraft, !isReadOnly, isDirty(comparedTo: entry.value) else { return }
        session.setDefault(entry.key, to: value)
    }
}

// MARK: - Add

private struct AddDefaultSheet: View {
    let existingKeys: Set<String>
    let onAdd: (String, PlistValue) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var kind: PlistValue.Kind = .string
    @State private var text = ""
    @State private var bool = true
    @State private var date = Date.now

    private static let kinds: [PlistValue.Kind] = [.string, .integer, .double, .bool, .date]

    private var value: PlistValue? {
        switch kind {
        case .bool: .bool(bool)
        case .date: .date(date)
        default: PlistValue.parse(text, as: kind)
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
                    .font(.code(.body))
                if existingKeys.contains(trimmedKey) {
                    Text("A key with this name exists; adding will overwrite it.")
                        .font(.caption)
                        .foregroundStyle(.readable(.orange))
                }
                Picker("Type", selection: $kind) {
                    ForEach(Self.kinds, id: \.self) { Text($0.title).tag($0) }
                }
                switch kind {
                case .bool: Toggle("Value", isOn: $bool)
                case .date: DatePicker("Value", selection: $date)
                default:
                    // The label stays in the form's font; only the value is code.
                    LabeledContent("Value") {
                        TextField("Value", text: $text).labelsHidden().font(.code(.body))
                    }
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
            case .json: DataPreview(data: Data(value.prettyJSON.utf8), contentType: "application/json")
            case .tree: PlistOutline(value: value)
            }
        }
    }
}
