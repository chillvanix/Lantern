//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit
import SwiftUI

struct LogsView: View {
    /// Who wrote a line, in the terms of the app's platform: the app's own logging
    /// (Lantern.log, and Timber on Android), the system log (os_log / Logcat), stdout.
    enum Source: CaseIterable, Identifiable {
        case all, app, system, output

        func matches(_ origin: LogEntry.Origin) -> Bool {
            switch self {
            case .all: true
            case .app: origin == .lantern || origin == .timber
            case .system: origin == .osLog || origin == .logcat
            case .output: origin == .standardOutput
            }
        }

        func title(on platform: Platform?) -> String {
            let isAndroid = platform == .android
            return switch self {
            case .all: "All"
            case .app: isAndroid ? "Lantern.log & Timber" : "Lantern.log"
            case .system: isAndroid ? "Logcat" : "os_log"
            case .output: isAndroid ? "System.out" : "print"
            }
        }

        var id: Self { self }
    }

    let session: Session

    @State private var query = ""
    @State private var levels = Set(LogLevel.allCases)
    @State private var source = Source.all
    @State private var category: String?
    @State private var follows = true
    @State private var selection = Set<LogEntry.ID>()

    private var store: LogStore { session.logs }

    private var rows: [LogEntry] {
        store.entries.filter { entry in
            levels.contains(entry.level)
                && source.matches(entry.origin)
                && (category == nil || entry.category == category)
                && (query.isEmpty || entry.message.localizedCaseInsensitiveContains(query)
                    || entry.category.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            filterBar
            ScrollViewReader { proxy in
                List(rows, selection: $selection) { entry in
                    LogRow(entry: entry)
                        .tag(entry.id)
                        .id(entry.id)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 8))
                        .listRowBackground(entry.level >= .error ? entry.level.color.opacity(0.08) : nil)
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 22)
                .onChange(of: rows.last?.id) { _, last in
                    guard follows, let last else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .bottom) }
                }
                .onAppear {
                    if let last = rows.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .contextMenu(forSelectionType: LogEntry.ID.self) { ids in
                Button("Copy") { copy(ids) }
                if let id = ids.first, let entry = store.entries.first(where: { $0.id == id }) {
                    Button("Show Only “\(entry.category)”") { category = entry.category }
                }
            }
            .onCopyCommand { copy(selection).map { [NSItemProvider(object: $0 as NSString)] } ?? [] }
            .overlay { emptyState(rows) }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Filter messages")
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $follows) { Label("Follow", systemImage: "arrow.down.to.line") }
                    .help("Keep the newest entry in view")
                Button(role: .destructive) { session.clearLogs() } label: { Label("Clear", systemImage: "trash") }
                    .help("Clear console (⇧⌘K)")
                    .disabled(store.entries.isEmpty)
            }
        }
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(LogLevel.allCases, id: \.self) { level in
                LevelChip(level: level, count: store.entries.count { $0.level == level }, isOn: levels.contains(level)) {
                    if levels.contains(level) { levels.remove(level) } else { levels.insert(level) }
                }
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            Picker("Source", selection: $source) {
                ForEach(Source.allCases) { Text($0.title(on: session.info?.platform)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Menu {
                Picker("Category", selection: $category) {
                    Text("All Categories").tag(String?.none)
                    Divider()
                    ForEach(store.categories, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(category ?? "All Categories")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            Text("\(rows.count) of \(store.entries.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .filterBar()
    }

    @ViewBuilder private func emptyState(_ rows: [LogEntry]) -> some View {
        if store.entries.isEmpty {
            ContentUnavailableView {
                Label("Console Is Empty", systemImage: "text.alignleft")
            } description: {
                Text("Messages from Lantern.log(…) and the app's os.Logger output stream in here.")
            }
        } else if rows.isEmpty {
            ContentUnavailableView("No Matching Entries", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("Adjust the level, source or category filters."))
        }
    }

    @discardableResult
    private func copy(_ ids: Set<LogEntry.ID>) -> String? {
        let text = store.entries.filter { ids.contains($0.id) }
            .map { "\(Format.clock($0.date)) [\($0.level.title)] [\($0.category)] \($0.message)" }
            .joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        Pasteboard.copy(text)
        return text
    }
}

private struct LogRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Format.clock(entry.date))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
            Image(systemName: entry.level.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(entry.level.color)
                .frame(width: 14)
                .help(entry.level.title)
            Text(entry.category)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Palette.color(for: entry.category))
                .frame(width: 92, alignment: .leading)
                .lineLimit(1)
            Text(entry.message)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(entry.level == .debug ? .secondary : .primary)
                .lineLimit(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let location = entry.location {
                Text(location)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else if entry.origin == .osLog {
                Text(entry.subsystem)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .padding(.leading, 8)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1)
                .fill(entry.level.color.opacity(entry.level >= .warning ? 0.9 : 0.35))
                .frame(width: 2.5)
                .padding(.vertical, 2)
        }
    }
}

private struct LevelChip: View {
    let level: LogLevel
    let count: Int
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: level.symbol).font(.system(size: 10, weight: .semibold))
                Text(level.title)
                if count >= 1 {
                    Text("\(count)").monospacedDigit().opacity(0.7)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(isOn ? level.color : .secondary)
            .background(isOn ? level.color.opacity(0.14) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? .clear : Color.hairline, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isOn ? "Hide \(level.title.lowercased()) messages" : "Show \(level.title.lowercased()) messages")
    }
}
