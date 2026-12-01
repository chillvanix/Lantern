//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Alamofire
import Foundation
import Moya
import SwiftUI

/// The same request through the four ways apps usually make one, each to its own URL:
///
///     URLSession.shared   …/todos/1
///     custom URLSession   …/todos/2
///     Alamofire           …/todos/3
///     Moya                …/todos/4
///
/// Mock one of them in Lantern (or all with `https://jsonplaceholder.typicode.com/todos/*`)
/// and tap again: the row shows what the app actually received.
enum NetworkStack: String, CaseIterable, Identifiable {
    case shared, custom, alamofire, moya

    var id: Self { self }

    var title: String {
        switch self {
        case .shared: "URLSession.shared"
        case .custom: "Custom URLSession"
        case .alamofire: "Alamofire"
        case .moya: "Moya"
        }
    }

    var symbol: String {
        switch self {
        case .shared: "globe"
        case .custom: "gearshape.2"
        case .alamofire: "flame"
        case .moya: "m.circle"
        }
    }

    var todoID: Int { NetworkStack.allCases.firstIndex(of: self)! + 1 }
    var url: URL { URL(string: "https://jsonplaceholder.typicode.com/todos/\(todoID)")! }

    /// What came back, as the app sees it.
    struct Outcome: Equatable {
        var status: Int?
        var summary: String
        var duration: TimeInterval
        var isError = false
    }

    func fetch() async -> Outcome {
        let clock = ContinuousClock()
        let start = clock.now
        var outcome: Outcome
        do {
            let (status, data) = try await perform()
            outcome = Outcome(status: status, summary: Self.summarize(data), duration: 0)
        } catch {
            outcome = Outcome(status: nil, summary: error.localizedDescription, duration: 0, isError: true)
        }
        let elapsed = clock.now - start
        outcome.duration = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return outcome
    }

    private func perform() async throws -> (Int, Data) {
        switch self {
        case .shared:
            let (data, response) = try await URLSession.shared.data(from: url)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        case .custom:
            let (data, response) = try await CustomSessionAPI.session.data(from: url)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        case .alamofire:
            let response = await AlamofireAPI.session.request(url).serializingData(emptyResponseCodes: Set(100...599)).response
            if let error = response.error, response.response == nil { throw error }
            return (response.response?.statusCode ?? 0, response.data ?? Data())
        case .moya:
            return try await MoyaAPI.request(.todo(id: todoID))
        }
    }

    /// The todo's title when the body is one, otherwise the start of whatever arrived.
    private static func summarize(_ data: Data) -> String {
        if let todo = try? JSONDecoder().decode(Todo.self, from: data), let title = todo.title {
            return "“\(title)”" + (todo.completed == true ? " ✓" : "")
        }
        if data.isEmpty { return "(empty body)" }
        let text = String(decoding: data.prefix(120), as: UTF8.self)
        return text.replacingOccurrences(of: "\n", with: " ")
    }
}

private struct Todo: Decodable {
    let title: String?
    let completed: Bool?
}

// MARK: - The four stacks

/// A session the app builds by hand, with its own delegate and headers, and a protocol
/// list it sets itself. Lantern reaches it only through `interceptsAllSessions`
/// (or, without the SDK, "Relaunch with Lantern").
enum CustomSessionAPI {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["X-Client": "Brew/custom-session"]
        configuration.protocolClasses = [] // what a library would do to drop everyone else's
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration, delegate: CustomSessionDelegate(), delegateQueue: nil)
    }()
}

nonisolated private final class CustomSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        print("Brew custom session: \(task.originalRequest?.url?.lastPathComponent ?? "?") took \(metrics.taskInterval.duration) s")
    }
}

/// Moya on top of its own Alamofire session.
enum MoyaAPI {
    enum Target: TargetType {
        case todo(id: Int)

        var baseURL: URL { URL(string: "https://jsonplaceholder.typicode.com")! }
        var path: String {
            switch self {
            case .todo(let id): "/todos/\(id)"
            }
        }
        var method: Moya.Method { .get }
        var task: Moya.Task { .requestPlain }
        var headers: [String: String]? { ["Accept": "application/json"] }
        var sampleData: Data { Data() }
    }

    static let provider = MoyaProvider<Target>()

    /// Status and body: `Moya.Response` isn't `Sendable`, so it stays in the callback.
    static func request(_ target: Target) async throws -> (Int, Data) {
        try await withCheckedThrowingContinuation { continuation in
            provider.request(target) { result in
                switch result {
                case .success(let response): continuation.resume(returning: (response.statusCode, response.data))
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - UI

struct NetworkStacksSection: View {
    @State private var outcomes: [NetworkStack: NetworkStack.Outcome] = [:]
    @State private var running: Set<NetworkStack> = []

    var body: some View {
        Section {
            ForEach(NetworkStack.allCases) { stack in
                Button { run(stack) } label: { row(stack) }
                    .buttonStyle(.plain)
            }
            Button("Run all four", systemImage: "arrow.triangle.2.circlepath") {
                NetworkStack.allCases.forEach(run)
            }
        } header: {
            Label("Mock playground", systemImage: "theatermasks")
        } footer: {
            Text("""
                Same request, four stacks, each to its own /todos/N. In Lantern: Network › right-click a row › \
                Mock This Response…, change the body or status, tap again. \
                Pattern …/todos/* mocks all four.
                """)
        }
    }

    private func row(_ stack: NetworkStack) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: stack.symbol)
                .foregroundStyle(.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(stack.title).font(.body.weight(.medium))
                    Text("/todos/\(stack.todoID)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                if let outcome = outcomes[stack] {
                    Text(outcome.summary)
                        .font(.footnote.monospaced())
                        .foregroundStyle(outcome.isError ? .red : .secondary)
                        .lineLimit(3)
                } else {
                    Text("Tap to fetch").font(.footnote).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            if running.contains(stack) {
                ProgressView()
            } else if let outcome = outcomes[stack] {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(outcome.status.map(String.init) ?? "ERR")
                        .font(.caption.monospaced().weight(.bold))
                        .foregroundStyle(color(for: outcome))
                    Text(outcome.duration, format: .number.precision(.fractionLength(2)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    + Text(" s").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func color(for outcome: NetworkStack.Outcome) -> Color {
        guard let status = outcome.status else { return .red }
        switch status {
        case 200..<300: return .green
        case 300..<400: return .blue
        case 400..<500: return .orange
        default: return .red
        }
    }

    private func run(_ stack: NetworkStack) {
        guard !running.contains(stack) else { return }
        running.insert(stack)
        _Concurrency.Task { // Moya has a `Task` too
            let outcome = await stack.fetch()
            outcomes[stack] = outcome
            running.remove(stack)
        }
    }
}
