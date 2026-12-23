//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternKit

@Suite("Host queries")
struct QueryTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func transaction(
        _ url: String, method: String = "GET", status: Int? = 200, state: HTTPTransaction.State = .completed,
        body: String? = nil, at offset: TimeInterval = 0
    ) -> HTTPTransaction {
        HTTPTransaction(
            startDate: start.addingTimeInterval(offset), url: url, method: method,
            requestBody: body.map { HTTPBody(data: Data($0.utf8), totalSize: $0.utf8.count, contentType: "application/json") },
            state: state, statusCode: status
        )
    }

    @Test func emptyQueryMatchesEverything() {
        #expect(TransactionQuery().matches(transaction("https://a.test/x")))
        #expect(LogQuery().matches(LogEntry(level: .debug, subsystem: "", category: "", message: "", origin: .lantern)))
    }

    @Test func transactionMethodIsCaseInsensitive() {
        let post = transaction("https://a.test", method: "POST")
        #expect(TransactionQuery(method: "post").matches(post))
        #expect(!TransactionQuery(method: "GET").matches(post))
    }

    @Test func transactionStatusRangeExcludesRequestsWithoutAStatus() {
        let query = TransactionQuery(statusCodes: 400...499)
        #expect(query.matches(transaction("https://a.test", status: 404)))
        #expect(!query.matches(transaction("https://a.test", status: 500)))
        #expect(!query.matches(transaction("https://a.test", status: nil, state: .pending)))
    }

    @Test func transactionOutcomes() {
        let failedTransport = transaction("https://a.test", status: nil, state: .failed)
        let serverError = transaction("https://a.test", status: 503)
        let pending = transaction("https://a.test", status: nil, state: .pending)
        let succeeded = transaction("https://a.test")
        let failed = TransactionQuery(outcome: .failed)
        #expect(failed.matches(failedTransport) && failed.matches(serverError))
        #expect(!failed.matches(pending) && !failed.matches(succeeded))
        #expect(TransactionQuery(outcome: .pending).matches(pending))
        #expect(!TransactionQuery(outcome: .pending).matches(succeeded))
    }

    @Test func transactionTextSearchesURLAndGraphQLOperation() {
        let graphQL = transaction("https://a.test/graphql", method: "POST", body: #"{"query":"query GetMenu { items }"}"#)
        #expect(TransactionQuery(text: "getmenu").matches(graphQL))
        #expect(TransactionQuery(text: "GRAPHQL").matches(graphQL))
        #expect(!TransactionQuery(text: "orders").matches(graphQL))
    }

    @Test func transactionHostAndSince() {
        let early = transaction("https://api.example.com/a", at: 0)
        let late = transaction("https://cdn.example.com/b", at: 60)
        #expect(TransactionQuery(host: "API.example").matches(early))
        #expect(!TransactionQuery(host: "api.").matches(late))
        #expect(!TransactionQuery(since: start.addingTimeInterval(30)).matches(early))
        #expect(TransactionQuery(since: start.addingTimeInterval(30)).matches(late))
    }

    @Test func logLevelsAtLeast() {
        #expect(LogQuery.levels(atLeast: .warning) == [.warning, .error, .fault])
        #expect(LogQuery.levels(atLeast: .debug) == Set(LogLevel.allCases))
    }

    @Test func logConditions() {
        let entry = LogEntry(date: start, level: .error, subsystem: "app", category: "Checkout", message: "Payment declined", origin: .osLog)
        #expect(LogQuery(levels: LogQuery.levels(atLeast: .error)).matches(entry))
        #expect(!LogQuery(levels: [.debug]).matches(entry))
        #expect(LogQuery(origin: .osLog, category: "Checkout").matches(entry))
        #expect(!LogQuery(origin: .standardOutput).matches(entry))
        #expect(LogQuery(text: "DECLINED").matches(entry))
        #expect(LogQuery(text: "checkout").matches(entry))
        #expect(!LogQuery(text: "refund").matches(entry))
        #expect(!LogQuery(since: start.addingTimeInterval(1)).matches(entry))
    }

    @Test func curlQuotesEverythingForTheShell() {
        var request = transaction("https://a.test/it's", method: "POST", body: #"{"a":"b'c"}"#)
        request.requestHeaders = [HTTPHeader(name: "X-Token", value: "a b")]
        #expect(request.curlCommand == """
            curl \\
              -X 'POST' \\
              'https://a.test/it'\\''s' \\
              -H 'X-Token: a b' \\
              --data-raw '{"a":"b'\\''c"}'
            """)
    }

    @Test func curlKeepsTheMethodOfARequestWithABody() {
        #expect(transaction("https://a.test", method: "GET", body: "{}").curlCommand.contains("-X 'GET'"))
        #expect(!transaction("https://a.test", method: "GET").curlCommand.contains("-X"))
        #expect(transaction("https://a.test", method: "HEAD").curlCommand.contains("--head"))
        #expect(!transaction("https://a.test", method: "HEAD").curlCommand.contains("-X"))
    }

    /// A cut or binary body mustn't be sent as if it were the whole one, nor left out unsaid.
    @Test func curlReadsABodyItCannotHoldFromAFile() {
        var cut = transaction("https://a.test", method: "POST", body: "abc")
        cut.requestBody?.totalSize = 10
        var binary = transaction("https://a.test", method: "POST", body: "abc")
        binary.requestBody?.data = Data([0xFF, 0xD8])
        binary.requestBody?.totalSize = 2
        for request in [cut, binary] {
            #expect(request.curlCommand.contains("--data-binary '@request-body'"))
            #expect(request.curlNote?.contains("request-body") == true)
        }
        #expect(transaction("https://a.test", method: "POST", body: "abc").curlNote == nil)
    }
}
