//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The requests of one app, oldest first, kept within bounds: an app left running for days next to
/// Lantern would otherwise fill the Mac's memory with response bodies.
public struct TransactionLog: Sendable {
    /// Five times what the app itself keeps, so that a long session stays readable.
    public static let maximumCount = 5_000
    public static let maximumBodyBytes = 256 * 1_024 * 1_024

    public private(set) var transactions: [HTTPTransaction] = []
    private var index: [UUID: Int] = [:]
    private var bodyBytes = 0
    /// Everything before this position has had its bodies dropped already.
    private var firstWithBodies = 0
    private let maximumCount: Int
    private let maximumBodyBytes: Int

    public init(maximumCount: Int = Self.maximumCount, maximumBodyBytes: Int = Self.maximumBodyBytes) {
        self.maximumCount = maximumCount
        self.maximumBodyBytes = maximumBodyBytes
    }

    /// Adds new requests and replaces the ones already known. After a reconnect the app's history
    /// may be shorter than what's here, so nothing is removed for not being in it.
    public mutating func apply(_ batch: [HTTPTransaction]) {
        for transaction in batch {
            bodyBytes += transaction.bodyBytes
            if let position = index[transaction.id] {
                bodyBytes -= transactions[position].bodyBytes
                transactions[position] = transaction
                firstWithBodies = min(firstWithBodies, position)
            } else {
                index[transaction.id] = transactions.count
                transactions.append(transaction)
            }
        }
        dropOldest()
        dropOldBodies()
    }

    public mutating func clear() {
        self = TransactionLog(maximumCount: maximumCount, maximumBodyBytes: maximumBodyBytes)
    }

    private mutating func dropOldest() {
        guard transactions.count > maximumCount else { return }
        // A tenth more than needed: the index is rebuilt once in a while, not for every request.
        let dropped = transactions.count - maximumCount + maximumCount / 10
        bodyBytes -= transactions.prefix(dropped).reduce(0) { $0 + $1.bodyBytes }
        transactions.removeFirst(dropped)
        firstWithBodies = max(firstWithBodies - dropped, 0)
        index = Dictionary(uniqueKeysWithValues: transactions.enumerated().map { ($0.element.id, $0.offset) })
    }

    /// The oldest requests stay listed without their bodies, which then read as cut to nothing.
    private mutating func dropOldBodies() {
        while bodyBytes > maximumBodyBytes, firstWithBodies < transactions.count - 1 {
            bodyBytes -= transactions[firstWithBodies].bodyBytes
            transactions[firstWithBodies].requestBody?.data = Data()
            transactions[firstWithBodies].responseBody?.data = Data()
            firstWithBodies += 1
        }
    }
}

private extension HTTPTransaction {
    var bodyBytes: Int { (requestBody?.data.count ?? 0) + (responseBody?.data.count ?? 0) }
}
