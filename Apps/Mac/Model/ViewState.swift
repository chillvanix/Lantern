//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit

// What each tool's view is set to show: its search, filters, order and selection. Kept in the
// session rather than in the view, which is made anew every time a tool is opened, so looking at
// the logs and coming back finds the requests as they were.

struct DefaultsViewState {
    var query = ""
    var selection: DefaultsEntry.ID?
    var sortOrder = [KeyPathComparator(\DefaultsEntry.key)]
}

struct NetworkViewState {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", failed = "Failed", pending = "Pending"
        var id: Self { self }

        var outcome: TransactionQuery.Outcome? {
            switch self {
            case .all: nil
            case .failed: .failed
            case .pending: .pending
            }
        }
    }

    var query = ""
    var filter = Filter.all
    var method: String?
    var selection: HTTPTransaction.ID?
    var sortOrder = [KeyPathComparator(\HTTPTransaction.startDate, order: .reverse)]
    var detailTab = TransactionDetailView.Tab.response
}

struct LogsViewState {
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

    var query = ""
    var levels = Set(LogLevel.allCases)
    var source = Source.all
    var category: String?
    var follows = true
    var selection = Set<LogEntry.ID>()
}

struct FilesViewState {
    /// Filters the current folder only: opening another one clears it.
    var query = ""
    var selection: FileItem.ID?
    var sortOrder = [KeyPathComparator(\FileItem.name, comparator: .localizedStandard)]
}

struct MocksViewState {
    var selection: Set<MockRule.ID> = []
}
