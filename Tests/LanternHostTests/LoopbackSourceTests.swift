//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost

@Suite("Loopback discovery")
struct LoopbackSourceTests {
    @Test func reportsListeningPortsAndSkipsLinkedOnes() async throws {
        let listener = try ListeningSocket()
        defer { listener.close() }
        let port = listener.port
        let source = LoopbackSource(ports: port...port)

        #expect(await source.scan(skipping: []).listening == [.loopback(port: port)])
        #expect(await source.scan(skipping: [.loopback(port: port)]).listening.isEmpty)
    }

    @Test func refusesAnotherSourcesRoute() async {
        await #expect(throws: DiscoveryError.foreignRoute(.usb(deviceID: 1, port: 2))) {
            try await LoopbackSource().connection(to: .usb(deviceID: 1, port: 2))
        }
    }
}

/// A TCP socket listening on a free loopback port, so the probe has something to find.
private struct ListeningSocket {
    let descriptor: Int32
    let port: UInt16

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(descriptor, address, length) == 0 && listen(descriptor, 4) == 0 && getsockname(descriptor, address, &length) == 0
            }
        }
        guard descriptor >= 0, bound else { throw POSIXError(.EADDRNOTAVAIL) }
        self.descriptor = descriptor
        self.port = UInt16(bigEndian: address.sin_port)
    }

    func close() {
        Darwin.close(descriptor)
    }
}
