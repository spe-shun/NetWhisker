import Foundation
import Testing
@testable import NetWhiskerCore

struct NetworkEnvironmentDetailsTests {
    @MainActor
    @Test func detailReadsFollowPageVisibilityAndCoalesceChanges() async throws {
        let reader = ControlledReader()
        let inspector = NetworkEnvironmentInspector { path in await reader.read(path) }
        func path(_ id: String) -> EnvironmentGroup {
            EnvironmentGroup(id: id, title: id, symbol: "network", fields: [])
        }
        inspector.update(visible: false, changed: true, path: nil)
        #expect(!inspector.isLoading)
        #expect(reader.calls.isEmpty)

        inspector.update(visible: true, changed: false, path: path("opening"))
        try await waitFor { reader.calls == ["opening"] }
        inspector.update(visible: true, changed: true, path: path("intermediate"))
        inspector.update(visible: true, changed: true, path: path("latest"))
        #expect(reader.calls.count == 1)
        reader.finish()
        try await waitFor { reader.calls == ["opening", "latest"] }
        #expect(inspector.details?.configuration.first?.id == "opening")

        inspector.update(visible: false, changed: false, path: nil)
        #expect(inspector.details == nil && !inspector.isLoading)
        inspector.update(visible: true, changed: false, path: path("reopened"))
        reader.finish()
        try await waitFor { reader.calls.last == "reopened" }
        #expect(inspector.details == nil)
        #expect(inspector.isLoading)
        reader.finish()
        try await waitFor { !inspector.isLoading }
        #expect(inspector.details?.configuration.first?.id == "reopened")
        inspector.update(visible: true, changed: false, path: nil)
        #expect(!inspector.isLoading)
        #expect(reader.calls == ["opening", "latest", "reopened"])
    }

    @Test func routeTablePreservesFamilyScopeAndExpiry() {
        let records = LocalRouteTable.parse("""
        Routing tables

        Internet:
        Destination        Gateway            Flags        Netif Expire
        default            192.0.2.1          UGScg        en0
        192.0.2.7          link#5             UHLWI        en0   1120
        192.0.2.7          link#5             UHLWI        en0   1120

        Internet6:
        Destination        Gateway            Flags        Netif Expire
        default            fe80::1%en0        UGcg         en0
        default            fe80::1%utun0      UGcIg        utun0
        Other family:
        a                  b                  U            en9
        """)
        #expect(records.map(\.family) == ["IPv4", "IPv4", "IPv6", "IPv6"])
        #expect(records.map(\.interface) == ["en0", "en0", "en0", "utun0"])
        #expect(records.map(\.expires) == [nil, "1120", nil, nil])
        #expect(records[2].gateway == "fe80::1%en0")
        #expect(Set(records.map(\.id)).count == records.count)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while !condition() && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(3))
        }
        try #require(condition())
    }

    @MainActor
    private final class ControlledReader {
        var calls: [String] = []
        var gate: CheckedContinuation<Void, Never>?

        func read(_ path: EnvironmentGroup?) async -> NetworkEnvironmentDetails {
            if let path { calls.append(path.id) }
            await withCheckedContinuation { gate = $0 }
            return NetworkEnvironmentDetails(configuration: [path].compactMap { $0 }, interfaces: [])
        }

        func finish() {
            gate?.resume()
            gate = nil
        }
    }
}
