//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Alamofire
#if !NO_LANTERN
import Lantern
#endif
import OSLog
import SwiftData
import SwiftUI

struct PlaygroundView: View {
    @AppStorage("user.displayName") private var name = "Ivan"
    @AppStorage("settings.pushNotifications") private var notifications = true
    @AppStorage("settings.roastLevel") private var roast = 3
    @AppStorage("settings.milkPreference") private var milk = "oat"
    @AppStorage("app.launchCount") private var launches = 0

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Order.placedAt, order: .reverse) private var orders: [Order]
    @State private var lastResult: String?
    @State private var isBusy = false

    private let logger = Logger(subsystem: "dev.lantern.demo", category: "Playground")
    private let api = DemoAPI()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HeaderCard()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    TextField("Name", text: $name)
                    Toggle("Push notifications", isOn: $notifications)
                    Stepper("Roast level: \(roast)", value: $roast, in: 1...5)
                    Picker("Milk", selection: $milk) {
                        ForEach(["whole", "oat", "almond", "none"], id: \.self) { Text($0.capitalized) }
                    }
                    Button("Add a cart item", systemImage: "cart.badge.plus", action: addCartItem)
                } header: {
                    Label("Preferences", systemImage: "slider.horizontal.3")
                } footer: {
                    Text("Watch the Defaults tab update live on your Mac.")
                }

                NetworkStacksSection()

                Section {
                    action("Load menu", "list.bullet.rectangle") { try await api.menu() }
                    action("Place order (POST)", "bag") { try await api.placeOrder(milk: milk) }
                    action("Download an image", "photo") { try await api.image() }
                    action("Server error (500)", "exclamationmark.icloud") { try await api.status(500) }
                    action("Burst of 8 requests", "bolt.horizontal") { try await api.burst() }
                } header: {
                    Label("Network", systemImage: "network")
                }

                Section {
                    action("Fetch todos", "checklist") { try await AlamofireAPI.todos() }
                    action("Create a post (POST)", "square.and.pencil") { try await AlamofireAPI.createPost(milk: milk) }
                    action("Not found (404)", "questionmark.folder") { try await AlamofireAPI.notFound() }
                } header: {
                    Label("Alamofire", systemImage: "flame")
                } footer: {
                    Text("Recorded through interceptsAllSessions, so these can be mocked too. Without it, LanternMonitor would observe them instead.")
                }

                Section {
                    Button("Lantern.log — info", systemImage: "info.circle") {
                        Lantern.log("User \(name) opened the menu", category: "Menu")
                    }
                    Button("Lantern.log — error", systemImage: "xmark.octagon") {
                        Lantern.log("Payment declined: insufficient funds", level: .error, category: "Checkout")
                    }
                    Button("os.Logger — notice", systemImage: "bell") {
                        logger.notice("Loyalty points synced: \(Int.random(in: 100...2_000))")
                    }
                    Button("print()", systemImage: "text.cursor") {
                        print("🛒 cart:", UserDefaults.standard.array(forKey: "cart.items")?.count ?? 0, "items")
                    }
                    Button("NSLog", systemImage: "terminal") {
                        NSLog("Loyalty card refreshed for %@", name)
                    }
                    Button("os.Logger — fault", systemImage: "bolt.trianglebadge.exclamationmark") {
                        logger.fault("Database migration failed at step \(Int.random(in: 1...9))")
                    }
                } header: {
                    Label("Logs", systemImage: "text.alignleft")
                }

                Section {
                    Button("Save a receipt", systemImage: "doc.badge.plus", action: saveReceipt)
                    Button("Cache menu JSON", systemImage: "externaldrive.badge.plus") { Task { await cacheMenu() } }
                    Button("Clear caches", systemImage: "trash", role: .destructive, action: clearCaches)
                } header: {
                    Label("Files", systemImage: "folder")
                }

                Section {
                    Button("Place an order (SwiftData)", systemImage: "cup.and.saucer", action: placeOrder)
                    Button("Add a loyalty stamp (SQLite)", systemImage: "seal", action: addStamp)
                    if let latest = orders.first {
                        LabeledContent("Latest order", value: "\(latest.drinkName) · \(orders.count) in total")
                    }
                } header: {
                    Label("Database", systemImage: "cylinder.split.1x2")
                } footer: {
                    Text("Browse both databases and query them in the Database tab.")
                }

                if let lastResult {
                    Section("Last result") {
                        Text(lastResult).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Brew")
            .overlay(alignment: .top) {
                if isBusy { ProgressView().padding(8).background(.regularMaterial, in: Capsule()) }
            }
            .onAppear {
                launches += 1
                Order.seedIfEmpty(modelContext)
            }
        }
    }

    private func action(_ title: String, _ symbol: String, _ work: @escaping () async throws -> String) -> some View {
        Button(title, systemImage: symbol) {
            Task {
                isBusy = true
                defer { isBusy = false }
                do {
                    lastResult = try await work()
                } catch {
                    lastResult = "Failed: \(error.localizedDescription)"
                    Lantern.log("\(title) failed: \(error.localizedDescription)", level: .error, category: "Network")
                }
            }
        }
    }

    private func addCartItem() {
        var cart = UserDefaults.standard.array(forKey: "cart.items") as? [[String: Any]] ?? []
        let drinks = ["Flat White", "Cortado", "Cold Brew", "Cappuccino", "Matcha Latte"]
        cart.append(["name": drinks.randomElement()!, "quantity": Int.random(in: 1...3), "addedAt": Date.now])
        UserDefaults.standard.set(cart, forKey: "cart.items")
        Lantern.log("Cart now has \(cart.count) items", category: "Cart")
    }

    private func placeOrder() {
        let order = Order.random()
        modelContext.insert(order)
        try? modelContext.save()
        lastResult = "Ordered \(order.drinkName), size \(order.size)"
    }

    private func addStamp() {
        let count = LoyaltyJournal.record("stamp", customer: name)
        lastResult = "Loyalty events in loyalty.sqlite: \(count)"
    }

    private func saveReceipt() {
        let receipt: [String: Any] = ["orderId": "ord_\(UUID().uuidString.prefix(6).lowercased())", "total": Int.random(in: 80...400), "currency": "UAH"]
        let folder = URL.documentsDirectory.appending(path: "receipts")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: folder.appending(path: "\(receipt["orderId"]!).json"))
            lastResult = "Saved \(receipt["orderId"]!).json"
        }
    }

    private func cacheMenu() async {
        let folder = URL.cachesDirectory.appending(path: "menu")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? await api.menuData() {
            try? data.write(to: folder.appending(path: "menu.json"))
            lastResult = "Cached \(data.count) bytes"
        }
    }

    private func clearCaches() {
        try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "menu"))
        lastResult = "Caches cleared"
        Lantern.log("Caches cleared by user", level: .warning, category: "Storage")
    }
}

private struct HeaderCard: View {
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "cup.and.heat.waves.fill")
                .font(.system(size: 30))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(LinearGradient(colors: [.brown, .orange], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("Lantern is running").font(.headline)
                Text("Open Lantern on your Mac — this app shows up in its sidebar.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Public, key-less endpoints so the demo works out of the box.
struct DemoAPI {
    /// A session the app builds itself: instrumented explicitly, so only this one is recorded.
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        #if DEBUG && !NO_LANTERN
        Lantern.instrument(configuration)
        #endif
        return URLSession(configuration: configuration)
    }()

    func menuData() async throws -> Data {
        try await session.data(from: URL(string: "https://dummyjson.com/recipes?limit=5&select=name,cuisine,rating")!).0
    }

    func menu() async throws -> String {
        let data = try await menuData()
        return "Menu: \(data.count) bytes"
    }

    func placeOrder(milk: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://jsonplaceholder.typicode.com/posts")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "drink": "Flat White", "milk": milk, "quantity": 2, "pickup": "asap",
        ])
        let (_, response) = try await session.data(for: request)
        return "Order: HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
    }

    func image() async throws -> String {
        let (data, _) = try await session.data(from: URL(string: "https://picsum.photos/seed/brew/600/400")!)
        return "Image: \(data.count) bytes"
    }

    func status(_ code: Int) async throws -> String {
        let (_, response) = try await URLSession.shared.data(from: URL(string: "https://httpbin.org/status/\(code)")!)
        return "Status: HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
    }

    func burst() async throws -> String {
        try await withThrowingTaskGroup(of: Int.self) { group in
            for id in 1...8 {
                group.addTask {
                    let url = URL(string: "https://jsonplaceholder.typicode.com/todos/\(id)")!
                    return try await session.data(from: url).0.count
                }
            }
            var total = 0
            for try await bytes in group { total += bytes }
            return "Burst: \(total) bytes"
        }
    }
}

/// The same kind of calls through Alamofire, observed by LanternMonitor.
enum AlamofireAPI {
    static let session: Session = {
        #if DEBUG && !NO_LANTERN
        Session(eventMonitors: [LanternMonitor()])
        #else
        Session()
        #endif
    }()

    static func todos() async throws -> String {
        let data = try await session.request("https://jsonplaceholder.typicode.com/todos?_limit=5").serializingData().value
        return "Todos: \(data.count) bytes"
    }

    static func createPost(milk: String) async throws -> String {
        let response = await session.request(
            "https://jsonplaceholder.typicode.com/posts", method: .post,
            parameters: ["drink": "Cortado", "milk": milk], encoder: JSONParameterEncoder.default
        ).serializingData().response
        return "Post: HTTP \(response.response?.statusCode ?? 0)"
    }

    static func notFound() async throws -> String {
        let response = await session.request("https://jsonplaceholder.typicode.com/nope").serializingData().response
        return "Not found: HTTP \(response.response?.statusCode ?? 0)"
    }
}
