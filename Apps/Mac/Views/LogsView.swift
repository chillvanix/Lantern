//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit
import SwiftUI

struct LogsView: View {
    enum Source: String, CaseIterable, Identifiable {
        case all = "All", app = "Lantern.log", system = "os_log", output = "print"

        var origin: LogEntry.Origin? {
            switch self {
            case .all: nil
            case .app: .lantern
            case .system: .osLog
            case .output: .standardOutput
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
        let query = LogQuery(levels: levels, origin: source.origin, category: category, text: query)
        return store.entries.filter(query.matches)
    }

    var body: some View {
        let rows = rows
        // Counted once for both versions of the filter bar, not once per chip or per version.
        let counts = levelCounts
        ScrollViewReader { proxy in
            List(rows, selection: $selection) { entry in
                LogRow(entry: entry)
                    .tag(entry.id)
                    .id(entry.id)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 8))
                    .listRowBackground(entry.level >= .error ? ErrorRowBackground(color: entry.level.color) : nil)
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
        .filters {
            filterBarContent(showsLevelTitles: true, counts: counts, shown: rows.count)
        } compact: {
            filterBarContent(showsLevelTitles: false, counts: counts, shown: rows.count)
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

    private var levelCounts: [LogLevel: Int] {
        Dictionary(grouping: store.entries, by: \.level).mapValues(\.count)
    }

    /// The filter row; without level names (`showsLevelTitles` off) when the window is too
    /// narrow for them, rather than wrapping inside the chips. Narrower still, it scrolls.
    private func filterBarContent(showsLevelTitles: Bool, counts: [LogLevel: Int], shown: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(LogLevel.allCases, id: \.self) { level in
                LevelChip(level: level, count: counts[level, default: 0], isOn: levels.contains(level),
                          showsTitle: showsLevelTitles) {
                    if levels.contains(level) { levels.remove(level) } else { levels.insert(level) }
                }
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            // A menu like Categories beside it: four segments took half the bar.
            Menu {
                Picker("Source", selection: $source) {
                    Text("All Sources").tag(Source.all)
                    Divider()
                    ForEach(Source.allCases.filter { $0 != .all }) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(source == .all ? "All Sources" : source.rawValue)
            }
            .menuStyle(.borderlessButton)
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
            Spacer(minLength: 8)
            Text("\(shown) of \(store.entries.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
        }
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
                .font(.code(size: 11))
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
                .font(.code(size: 12))
                .foregroundStyle(entry.level == .debug ? .secondary : .primary)
                .lineLimit(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            // A fixed column, so every message wraps at the same edge whatever its source.
            Text(entry.location ?? (entry.origin == .osLog ? entry.subsystem : ""))
                .font(.code(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 190, alignment: .trailing)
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
    var showsTitle = true
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: level.symbol).font(.system(size: 10, weight: .semibold))
                if showsTitle {
                    Text(level.title)
                }
                if count >= 1 {
                    Text("\(count)").monospacedDigit().opacity(0.7)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(isOn ? level.color : .secondary)
            .background(isOn ? level.color.opacity(0.14) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? .clear : Color.hairline, lineWidth: 0.5))
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(level.title), \(count)")
        .help(isOn ? "Hide \(level.title.lowercased()) messages" : "Show \(level.title.lowercased()) messages")
    }
}

/// An error row's tint, inset and rounded like the stripes of the other tables.
private struct ErrorRowBackground: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(color.opacity(0.09))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
    }
}
