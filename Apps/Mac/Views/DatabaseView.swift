//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import LanternKit
import SwiftUI

/// The app's SQLite databases: tables on the left, a SQL editor and the result on the right.
/// Read-only throughout.
struct DatabaseView: View {
    let session: Session

    #if DEBUG
    @Environment(\.snapshotSelectsFirstRow) private var snapshotSelectsFirstRow
    #endif

    private var store: DatabaseStore { session.databases }

    var body: some View {
        @Bindable var store = store
        // Fixed panes rather than split views: inside the window's detail column a split view
        // doesn't fill the width and re-balances its panes whenever their content changes.
        HStack(spacing: 0) {
            DatabaseSidebar(store: store)
                .frame(width: 260)
            Divider()
            VStack(spacing: 0) {
                editor
                    .frame(height: 140)
                Divider()
                ResultTable(result: store.result, rows: store.rows, error: store.queryError,
                            isStatementWaiting: !store.sql.isEmpty && !store.isRunning, selection: $store.selectedRow)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { emptyState }
        .task {
            if !store.hasLoaded { await store.reload() }
            #if DEBUG
            if snapshotSelectsFirstRow, let table = store.schema?.tables.first(where: { !$0.isInternal && $0.kind == .table }) {
                store.browse(table)
            }
            #endif
        }
        .task(id: store.selectedPath) { await store.watchSelectedDatabase() }
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Button("Copy as Tab-Separated Text") { store.result.map { Pasteboard.copy($0.tabSeparated()) } }
                    Button("Copy as JSON") { store.result.map { Pasteboard.copy($0.json()) } }
                } label: {
                    Label("Copy Result", systemImage: "doc.on.doc")
                }
                .disabled(store.queryError != nil || store.result?.rows.isEmpty ?? true)
                Button { Task { await store.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
        .inspector(isPresented: Binding(get: { store.selectedRow != nil && store.queryError == nil }, set: { if !$0 { store.selectedRow = nil } })) {
            Group {
                if let result = store.result, let index = store.selectedRow, result.rows.indices.contains(index) {
                    RowInspector(columns: result.columns, values: result.rows[index])
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 340, max: 560)
        }
    }

    private var editor: some View {
        @Bindable var store = store
        return VStack(spacing: 0) {
            CodeEditor(text: $store.sql, highlightsJSON: false)
                .overlay(alignment: .topLeading) {
                    if store.sql.isEmpty {
                        Text("SELECT …")
                            .font(.code(size: 12.5))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, CodeEditor.textOrigin.x)
                            .padding(.top, CodeEditor.textOrigin.y)
                            .allowsHitTesting(false)
                    }
                }
            HStack(spacing: 10) {
                Button {
                    store.run()
                } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(store.selectedPath == nil || store.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                // A slot of its own, so the status beside it never moves when the spinner shows.
                ProgressView()
                    .controlSize(.small)
                    .opacity(store.showsProgress ? 1 : 0)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if store.hasNewData {
                    Button { Task { await store.refresh() } } label: {
                        Label("The data changed — Refresh", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(Color.lantern)
                    .help(store.schema?.isWAL == false
                          ? "This database has no write-ahead log: while Lantern reads it, the app can't save, so it isn't read again by itself."
                          : "This statement takes a while, so it isn't run again by itself on every change.")
                } else if store.result != nil, store.queryError == nil, store.schema?.isWAL != false {
                    Label("Live", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Quick statements run again by themselves when the app writes to the database.")
                }
                Spacer()
                Badge(text: "READ-ONLY", color: .secondary)
                    .help("Lantern runs SELECT, PRAGMA and EXPLAIN statements, never ones that change data.")
            }
            .filterBar()
        }
    }

    private var status: String {
        if store.queryError != nil { return "Failed" }
        guard let result = store.result else { return "⌘↩ runs the statement" }
        let rows = result.rows.count == 1 ? "1 row" : "\(result.rows.count) rows"
        let more = result.hasMoreRows ? " (more not shown)" : ""
        return "\(rows)\(more) · \(Format.duration(result.duration))"
    }

    @ViewBuilder private var emptyState: some View {
        if let error = store.listError {
            ContentUnavailableView("Can't Read Databases", systemImage: "exclamationmark.triangle", description: Text(error))
                .background(.background)
        } else if !store.hasLoaded {
            ProgressView("Looking for databases…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
        } else if store.files.isEmpty {
            ContentUnavailableView {
                Label("No Databases", systemImage: "cylinder.split.1x2")
            } description: {
                Text("No SQLite files in the app's sandbox or App Group containers. Core Data and SwiftData create theirs on first use.")
            } actions: {
                Button("Look Again") { Task { await store.reload() } }
            }
            .background(.background)
        }
    }
}

// MARK: - Sidebar

private struct DatabaseSidebar: View {
    let store: DatabaseStore
    /// The highlighted table: follows the editor (see `syncSelection`), and picking one browses
    /// it once the selection settles.
    @State private var selection: String?
    @State private var pendingBrowse: Task<Void, Never>?

    private var tables: [DatabaseTable] { store.schema?.tables ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Menu {
                    ForEach(store.files) { file in
                        Button(file.path) { Task { await store.select(file.path) } }
                    }
                } label: {
                    Label(store.selectedFile?.name ?? "Database", systemImage: "cylinder.split.1x2")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                if let file = store.selectedFile {
                    Text(details(of: file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(file.path)
                }
            }
            .filterBar()
            List(selection: $selection) {
                section("Tables", tables.filter { $0.kind == .table && !$0.isInternal })
                section("Views", tables.filter { $0.kind == .view })
                section("Internal", tables.filter { $0.kind == .table && $0.isInternal })
            }
            // Not `.sidebar`: inside the content, that style lays the sidebar's own material
            // under the list, a second glowing sidebar next to the window's.
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            // Picking the highlighted table again doesn't change the selection: a double-click
            // (or Return) browses it afresh. Only that one: a new pick is browsed by the selection.
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { names in
                if let table = tables.first(where: { names.contains($0.name) }), browsedTableName == table.name {
                    store.browse(table)
                }
            }
            // Holding ↓ through the list runs one statement, for the table it stops on.
            .onChange(of: selection) {
                guard let name = selection, name != browsedTableName,
                      let table = tables.first(where: { $0.name == name }) else { return }
                pendingBrowse?.cancel()
                pendingBrowse = Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    pendingBrowse = nil
                    store.browse(table)
                }
            }
            .onChange(of: store.sql, initial: true) { syncSelection() }
            .onChange(of: tables.map(\.name)) { syncSelection() }
            .overlay {
                if let error = store.schemaError {
                    ContentUnavailableView("Can't Open Database", systemImage: "exclamationmark.triangle", description: Text(error))
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ tables: [DatabaseTable]) -> some View {
        if !tables.isEmpty {
            Section(title) {
                ForEach(tables) { table in
                    HStack {
                        Image(systemName: table.kind == .view ? "eye" : "tablecells")
                            .foregroundStyle(Color.lantern)
                            .frame(width: 16)
                        Text(table.name)
                            .font(.code(.callout))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let count = table.rowCount {
                            Text(count.formatted())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(table.name)
                    .listRowSeparator(.hidden)
                    .help(table.columns.map { "\($0.name) \($0.type)".trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
                }
            }
        }
    }

    /// The table whose rows the result shows: the one whose browse statement is in the editor.
    private var browsedTableName: String? {
        tables.first { store.sql == DatabaseSources.browseQuery(for: $0.name) }?.name
    }

    /// The highlight follows the editor: once the statement is edited it's no longer a table's
    /// rows, and nothing stays highlighted. A pick still waiting to be browsed keeps its row.
    private func syncSelection() {
        if pendingBrowse == nil || browsedTableName != nil {
            selection = browsedTableName
        }
    }

    private func details(of file: DatabaseFile) -> String {
        let place = store.origin == .container ? "Read from the Simulator container" : "Read by the app"
        let wal = file.walSize.map { " + \(Format.bytes(Int($0))) log" } ?? ""
        return "\(Format.bytes(Int(file.size)))\(wal) · \(place)\n\(file.path)"
    }
}

// MARK: - Result

private struct ResultTable: View {
    let result: QueryResult?
    let rows: [ResultRow]
    let error: String?
    /// The editor holds a statement nobody has run, such as the app's previous launch's.
    let isStatementWaiting: Bool
    @Binding var selection: ResultRow.ID?

    // While a statement runs, whatever was shown stays until its answer replaces it: an empty
    // pane in between, even for one frame, reads as a flicker.

    var body: some View {
        if let error {
            ContentUnavailableView("Statement Failed", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if let result, !result.columns.isEmpty {
            Table(rows, selection: $selection) {
                TableColumnForEach(result.columns.indices, id: \.self) { index in
                    TableColumn(result.columns[index]) { row in
                        ValueCell(value: row.values.indices.contains(index) ? row.values[index] : .null)
                    }
                    .width(min: 50, ideal: 140)
                }
            }
            // New columns: a fresh table rather than one resized from the last. The same
            // columns (a live update) keep the table, with its scroll position and selection.
            .id(result.columns)
        } else if result != nil {
            ContentUnavailableView("No Rows", systemImage: "tablecells", description: Text("The statement returned no columns."))
        } else {
            ContentUnavailableView(
                isStatementWaiting ? "Not Run Yet" : "Pick a Table", systemImage: "tablecells",
                description: Text(isStatementWaiting ? "Press ⌘↩ to run the statement above, or choose a table on the left."
                                                     : "Choose one on the left, or write a statement above.")
            )
        }
    }
}

private struct ValueCell: View {
    let value: SQLValue

    var body: some View {
        switch value {
        case .null:
            Text("NULL").italic().foregroundStyle(.tertiary)
        case .blob:
            Text(value.summary).font(.code(.body)).foregroundStyle(.secondary)
        case .integer, .real:
            Text(value.summary).font(.code(.body))
        case .text(let text, _):
            Text(text.replacingOccurrences(of: "\n", with: " ⏎ ")).font(.code(.body)).lineLimit(1)
        }
    }
}

/// Every column of one row, in full: long text wraps, blobs get the file preview.
private struct RowInspector: View {
    let columns: [String]
    let values: [SQLValue]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(columns.indices, id: \.self) { index in
                    let value = values.indices.contains(index) ? values[index] : .null
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(columns[index]).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                            if value.isTruncated {
                                Label("cut", systemImage: "scissors").font(.caption2).foregroundStyle(.readable(.orange))
                                    .help("Values over \(Format.bytes(DatabaseQuery.maximumValueSize)) are cut.")
                            }
                            CopyButton(text: { value.plainText }, label: "Copy").labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        content(for: value)
                    }
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func content(for value: SQLValue) -> some View {
        switch value {
        case .blob(let data, _):
            DataPreview(data: data)
                .frame(minHeight: 80, maxHeight: 260)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        case .null:
            Text("NULL").italic().foregroundStyle(.tertiary)
        default:
            Text(value.summary)
                .font(.code(.callout))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
