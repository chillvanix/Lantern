//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost
import LanternKit
import SwiftUI

struct LogsView: View {
    private typealias Source = LogsViewState.Source

    @Bindable var session: Session

    /// The entries the list holds: with all 20,000 a store keeps, each new message would stall it.
    @State private var window = LogWindow()

    private var store: LogStore { session.logs }

    private var query: LogQuery {
        let state = session.logsView
        return LogQuery(levels: state.levels, origin: state.source.origin, category: state.category, text: state.query)
    }

    private var rows: [LogEntry] { store.entries.filter(query.matches) }

    /// The newest page again; with Follow off it then stays put while new entries arrive.
    private func resetWindow() {
        window.follow()
        if !session.logsView.follows { window.hold(rows) }
    }

    var body: some View {
        let matching = rows
        let rows = window.shown(of: matching)
        let hidden = matching.count - rows.count
        // Counted once for both versions of the filter bar, not once per chip or per version.
        let counts = levelCounts
        ScrollViewReader { proxy in
            List(selection: $session.logsView.selection) {
                if hidden > 0 {
                    Button("Show \(min(hidden, LogWindow.page).formatted()) Earlier of \(hidden.formatted()) Hidden") {
                        window.showEarlier(of: matching)
                    }
                        .buttonStyle(.link)
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                }
                ForEach(rows) { entry in
                    LogRow(entry: entry)
                        .tag(entry.id)
                        .id(entry.id)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 8))
                        .listRowBackground(entry.level >= .error ? ErrorRowBackground(color: entry.level.color) : nil)
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 22)
            .onChange(of: rows.last?.id) { _, last in
                guard session.logsView.follows, let last else { return }
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: session.logsView.follows) { _, follows in
                resetWindow()
                if follows, let last = rows.last?.id { proxy.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: query) { resetWindow() }
            .onAppear {
                resetWindow()
                if let last = rows.last?.id { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .contextMenu(forSelectionType: LogEntry.ID.self) { ids in
            Button("Copy") { copy(ids) }
            if let id = ids.first, let entry = store.entries.first(where: { $0.id == id }) {
                Button("Show Only “\(entry.category)”") { session.logsView.category = entry.category }
            }
        }
        .onCopyCommand { copy(session.logsView.selection).map { [NSItemProvider(object: $0 as NSString)] } ?? [] }
        .overlay { emptyState(hasMatches: !matching.isEmpty) }
        .filters {
            filterBarContent(showsLevelTitles: true, counts: counts, shown: matching.count)
        } compact: {
            filterBarContent(showsLevelTitles: false, counts: counts, shown: matching.count)
        }
        .searchable(text: $session.logsView.query, placement: .toolbar, prompt: "Filter messages")
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $session.logsView.follows) { Label("Follow", systemImage: "arrow.down.to.line") }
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
        let state = session.logsView
        return HStack(spacing: 6) {
            ForEach(LogLevel.allCases, id: \.self) { level in
                LevelChip(level: level, count: counts[level, default: 0], isOn: state.levels.contains(level),
                          showsTitle: showsLevelTitles) {
                    session.logsView.levels.formSymmetricDifference([level])
                }
            }
            Divider().frame(height: 16).padding(.horizontal, 4)
            // A menu like Categories beside it: four segments took half the bar.
            Menu {
                Picker("Source", selection: $session.logsView.source) {
                    Text("All Sources").tag(Source.all)
                    Divider()
                    ForEach(Source.allCases.filter { $0 != .all }) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(state.source == .all ? "All Sources" : state.source.rawValue)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Menu {
                Picker("Category", selection: $session.logsView.category) {
                    Text("All Categories").tag(String?.none)
                    Divider()
                    ForEach(store.categories, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(state.category ?? "All Categories")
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

    @ViewBuilder private func emptyState(hasMatches: Bool) -> some View {
        if store.entries.isEmpty {
            ContentUnavailableView {
                Label("Console Is Empty", systemImage: "text.alignleft")
            } description: {
                Text("Messages from Lantern.log(…) and the app's os.Logger output stream in here.")
            }
        } else if !hasMatches {
            ContentUnavailableView("No Matching Entries", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("Adjust the search, level, source or category filters."))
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
                .foregroundStyle(.secondary)
            Image(systemName: entry.level.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.readable(entry.level.color))
                .frame(width: 14)
                .help(entry.level.title)
                .accessibilityLabel(entry.level.title)
            Text(entry.category)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.readable(Palette.color(for: entry.category)))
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
                .foregroundStyle(.secondary)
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
            .foregroundStyle(isOn ? AnyShapeStyle(.readable(level.color)) : AnyShapeStyle(.secondary))
            .background(isOn ? level.color.opacity(0.14) : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? .clear : Color.hairline, lineWidth: 0.5))
            .contentShape(Capsule())
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(level.title), \(count)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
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
