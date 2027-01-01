//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("Recorded requests")
struct TransactionLogTests {
    private func request(_ number: Int, body: Int = 0) -> HTTPTransaction {
        var transaction = HTTPTransaction(url: "https://a.test/\(number)", method: "GET")
        if body > 0 { transaction.responseBody = HTTPBody(data: Data(count: body), totalSize: body, contentType: nil) }
        return transaction
    }

    @Test func updatesReplaceAndHistoryMerges() {
        var log = TransactionLog()
        var first = request(1)
        log.apply([first, request(2)])
        first.statusCode = 200
        log.apply([first])
        #expect(log.transactions.count == 2 && log.transactions[0].statusCode == 200)
        log.clear()
        #expect(log.transactions.isEmpty)
    }

    @Test func theOldestRequestsGoFirst() {
        var log = TransactionLog(maximumCount: 10)
        let requests = (0..<25).map { request($0) }
        requests.forEach { log.apply([$0]) }
        #expect(log.transactions.count <= 10)
        #expect(log.transactions.last?.url == "https://a.test/24")
        var newest = requests[24]
        newest.statusCode = 404
        log.apply([newest])
        #expect(log.transactions.last?.statusCode == 404 && log.transactions.count { $0.id == newest.id } == 1, "still found after older ones went")
    }

    @Test func oldBodiesGoBeforeTheRequestsDo() {
        var log = TransactionLog(maximumBodyBytes: 250)
        let requests = (0..<5).map { request($0, body: 100) }
        requests.forEach { log.apply([$0]) }
        #expect(log.transactions.map { $0.responseBody?.data.count } == [0, 0, 0, 100, 100])
        #expect(log.transactions[0].responseBody?.totalSize == 100 && log.transactions[0].responseBody?.isTruncated == true)
        // The app sends its history again after a reconnect, bodies included.
        log.apply(requests)
        #expect(log.transactions.map { $0.responseBody?.data.count } == [0, 0, 0, 100, 100])
        log.apply([request(6, body: 1_000)])
        #expect(log.transactions.last?.responseBody?.data.count == 1_000, "the newest keeps its body, however large")
    }
}
