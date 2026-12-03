import Foundation
import Testing
@testable import NetWhiskerCore

/// Explicit opt-in: NETWHISKER_LIVE_TESTS=1 swift test --filter LiveQuerySmokeTests
/// Read-only networking. This suite has no network configuration writer and never changes DNS.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NETWHISKER_LIVE_TESTS"] == "1"), .serialized)
struct LiveQuerySmokeTests {
    @Test func systemDNSAndRouteSnapshot() async throws {
        let snapshot = try await SystemDNSResolver().resolve(domain: "www.google.com")
        #expect(!snapshot.addresses.isEmpty)
        #expect(snapshot.addresses.allSatisfy { IPAddress($0) != nil })
        print("LIVE DNS www.google.com: \(snapshot.addresses.joined(separator: ", "))")
        print("LIVE DNS warnings: \(snapshot.warnings.joined(separator: "; "))")
        for ip in snapshot.addresses {
            do { print("LIVE route \(ip): \(try await SystemRouteLookup().interface(for: ip))") }
            catch { print("LIVE route \(ip): \(error.localizedDescription)") }
        }
        let publicRoute = try await SystemRouteLookup().interface(for: "8.8.8.8")
        #expect(!publicRoute.isEmpty)
        print("LIVE route 8.8.8.8: \(publicRoute)")
    }

    @Test func oneExplicitPublicIPGeolocation() async throws {
        // No persisted cache: exactly one request for this explicitly chosen public address.
        // DNS answers from the first test are never sent to the geolocation service.
        let service = DBIPLocationService(defaults: nil)
        let result = try await service.locate(ip: "8.8.8.8")
        print("LIVE DB-IP 8.8.8.8: \(result.status.rawValue), \(result.text)")
        #expect(result.status == .available)
    }

    @Test func veryShortDNSDeadlineDoesNotHang() async throws {
        let start = ContinuousClock.now
        do {
            let snapshot = try await SystemDNSResolver(timeout: 0.000_001).resolve(domain: "www.google.com")
            // A cached answer may beat even this deadline; this still proves bounded completion.
            print("LIVE short deadline: \(snapshot.addresses.count) cached addresses; \(snapshot.warnings)")
        } catch {
            #expect(error is QueryFailure)
            print("LIVE short deadline: \(error.localizedDescription)")
        }
        #expect(start.duration(to: .now) < .seconds(2))
    }
}

struct SystemDNSCancellationTests {
    @Test func alreadyCancelledDNSDoesNotStartNetworkWork() async {
        let gate = DNSCancellationGate()
        let task = Task {
            await gate.wait()
            return try await SystemDNSResolver().resolve(domain: "www.google.com")
        }
        task.cancel()
        await gate.open()
        do { _ = try await task.value; Issue.record("Already cancelled DNS must throw CancellationError") }
        catch is CancellationError { }
        catch { Issue.record("Unexpected cancellation error: \(error)") }
    }
}

private actor DNSCancellationGate {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        if opened { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

/// Separate opt-in for an authorized account lookup. Never runs as part of normal tests.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NETWHISKER_ACCOUNT_LIVE_TESTS"] == "1"))
struct AccountLocationLiveSmokeTests {
    @Test func explicitPublicIPUsingConfiguredAccount() async throws {
        let store = LocationCredentialStore()
        let primary = try store.credential(for: .proxycheck)
        let secondary = try store.credential(for: .ipinfo)
        try #require(primary != nil || secondary != nil, "An account must be configured for this explicit smoke test")
        let result = try await SystemIPLocationService(defaults: nil).locate(ip: "8.8.8.8")
        print("LIVE account location 8.8.8.8: \(result.status.rawValue), \(result.text)")
        #expect(result.status == .available)
    }
}
