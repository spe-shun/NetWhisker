import Foundation
import Testing
@testable import NetWhiskerCore

struct QueryEngineTests {
    @Test(arguments: ["10.0.0.1", "172.31.255.255", "192.168.1.1", "127.0.0.1", "169.254.2.3", "100.64.1.2", "198.18.0.1", "198.19.255.255", "192.0.2.1", "198.51.100.1", "203.0.113.1", "224.0.0.1", "255.255.255.255", "0.0.0.0", "::1", "::", "fc00::1", "fe80::1", "fe80::1%en0", "ff02::1", "::ffff:127.0.0.1", "64:ff9b::a00:1", "2001:db8::1", "3fff::1", "2002:a00:1::1"])
    func blocksNonPublicAddresses(_ value: String) throws {
        let address = try #require(IPAddress(value))
        #expect(!address.isPublic)
        #expect(address.browserLeaksURL == nil)
    }

    @Test(arguments: ["1.1.1.1", "8.8.8.8", "172.32.0.1", "100.128.0.1", "2606:4700:4700::1111", "2001:4860:4860::8888"])
    func recognizesPublicAddresses(_ value: String) throws {
        let address = try #require(IPAddress(value))
        #expect(address.isPublic)
        #expect(address.browserLeaksURL?.host == "browserleaks.com")
    }

    @Test(arguments: ["example.com", "1.2.3.999", "1.2.3.4;echo", "--help", "", "[::1]", "::1%en0%lo0"])
    func rejectsInvalidAddresses(_ value: String) { #expect(IPAddress(value) == nil) }

    @Test func parsesRoutesWithoutInterpretingInterface() {
        #expect(SystemRouteLookup.parseInterface("route to: 1.1.1.1\n gateway: 1.2.3.4\n interface: utun7\n flags: <UP>") == "utun7")
        #expect(SystemRouteLookup.parseInterface("interface: en0") == "en0")
        #expect(SystemRouteLookup.parseInterface("route: not in table") == nil)
    }

    @Test func engineKeepsBothFamiliesAndIndependentEnrichmentErrors() async throws {
        let engine = SystemDomainQueryEngine(
            resolver: FixtureResolver(snapshot: DNSAddressSnapshot(addresses: ["1.1.1.1", "2606:4700:4700::1111", "1.1.1.1"], warnings: ["IPv6 查询超时，结果可能不完整"])),
            router: FailingRouter(),
            locator: FixtureLocator()
        )
        let result = try await engine.query(domain: "example.com")
        #expect(result.addresses.count == 2)
        #expect(Set(result.addresses.map(\.family)) == ["IPv4", "IPv6"])
        #expect(result.addresses.allSatisfy { $0.interface == nil && $0.routeError == "无路由" })
        #expect(result.addresses.allSatisfy { $0.location.status == .failed })
        #expect(result.warnings.count == 1)
        #expect(result.elapsed >= 0)
    }

    @Test func engineRejectsNoRecords() async {
        let engine = SystemDomainQueryEngine(resolver: FixtureResolver(snapshot: DNSAddressSnapshot(addresses: [])), router: FailingRouter(), locator: FixtureLocator())
        await #expect(throws: QueryFailure.self) { try await engine.query(domain: "example.com") }
    }

    @Test func engineLimitsAddressEnrichmentConcurrency() async throws {
        let router = CountingRouter()
        let engine = SystemDomainQueryEngine(resolver: FixtureResolver(snapshot: DNSAddressSnapshot(addresses: (1...9).map { "1.1.1.\($0)" })), router: router, locator: FixtureLocator())
        let result = try await engine.query(domain: "example.com")
        #expect(result.addresses.count == 9)
        #expect(await router.maximum <= 3)
    }

    @Test func geolocationNeverSendsNonPublicIPs() async throws {
        let client = FixtureHTTPClient()
        let service = DBIPLocationService(client: client, defaults: nil)
        for ip in ["127.0.0.1", "198.18.0.1", "::ffff:192.168.1.1", "fe80::1", "invalid"] {
            #expect(try await service.locate(ip: ip).status == .notPublic)
        }
        #expect(await client.calls == 0)
    }

    @Test func geolocationCachesAndExpiresAfter24Hours() async throws {
        let clock = TestClock()
        let client = FixtureHTTPClient()
        let service = DBIPLocationService(client: client, defaults: nil, now: { clock.date })
        let first = try await service.locate(ip: "1.1.1.1")
        #expect(first.text == "Australia · Queensland · South Brisbane")
        #expect(first.status == .available)
        _ = try await service.locate(ip: "1.1.1.1")
        #expect(await client.calls == 1)
        clock.advance(86_401)
        _ = try await service.locate(ip: "1.1.1.1")
        #expect(await client.calls == 2)
    }

    @Test func geolocationSharesInFlightRequest() async throws {
        let client = FixtureHTTPClient(delay: .milliseconds(30))
        let service = DBIPLocationService(client: client, defaults: nil)
        async let first = service.locate(ip: "1.1.1.1")
        async let second = service.locate(ip: "1.1.1.1")
        let results = try await [first, second]
        #expect(results[0] == results[1])
        #expect(await client.calls == 1)
    }

    @Test func geolocationPreservesProviderRateLimitAndBacksOff() async throws {
        let data = Data(#"{"errorCode":"LIMIT_EXCEEDED","error":"daily limit reached"}"#.utf8)
        let client = FixtureHTTPClient(response: GeoHTTPResponse(status: 429, data: data))
        let service = DBIPLocationService(client: client, defaults: nil)
        let result = try await service.locate(ip: "1.1.1.1")
        #expect(result.status == .rateLimited)
        #expect(result.text.contains("daily limit reached"))
        #expect(try await service.locate(ip: "8.8.8.8").status == .rateLimited)
        #expect(await client.calls == 1)
    }

    @Test(arguments: ["TEMPORARY_BLOCKED", "temporary_blocked", "TemPorary_BloCked"])
    func geolocationRecognizesProviderBlockRegardlessOfCase(_ code: String) async throws {
        let data = try JSONSerialization.data(withJSONObject: ["errorCode": code, "error": "access unavailable"])
        let client = FixtureHTTPClient(response: GeoHTTPResponse(status: 200, data: data))
        let service = DBIPLocationService(client: client, defaults: nil)
        let result = try await service.locate(ip: "1.1.1.1")
        #expect(result.status == .rateLimited)
        #expect(result.text.contains(code))
        #expect(try await service.locate(ip: "8.8.8.8") == result)
        #expect(await client.calls == 1)
    }

    @Test func geolocationRestoresBlockAcrossRestartAndExpiresIt() async throws {
        let suite = "NetWhiskerTest.BlockPersistence.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let clock = TestClock()
        let data = Data(#"{"errorCode":"TEMPORARY_BLOCKED","error":"service abuse detected"}"#.utf8)
        let initialClient = FixtureHTTPClient(response: GeoHTTPResponse(status: 403, data: data))
        let initial = DBIPLocationService(client: initialClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        let blocked = try await initial.locate(ip: "8.8.8.8")
        #expect(blocked.status == .rateLimited)
        #expect(await initialClient.calls == 1)
        let restoredClient = FixtureHTTPClient()
        let restored = DBIPLocationService(client: restoredClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await restored.locate(ip: "1.1.1.1") == blocked)
        #expect(await restoredClient.calls == 0)
        clock.advance(3_601)
        #expect(try await restored.locate(ip: "1.1.1.1").status == .available)
        #expect(await restoredClient.calls == 1)
    }

    @Test func geolocationPersistentBackoffNeverExceeds24Hours() async throws {
        let suite = "NetWhiskerTest.BlockMaximum.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let clock = TestClock()
        let data = Data(#"{"error":"access BLOCKED"}"#.utf8)
        let initialClient = FixtureHTTPClient(response: GeoHTTPResponse(status: 429, data: data, retryAfter: 7 * 86_400))
        let initial = DBIPLocationService(client: initialClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await initial.locate(ip: "8.8.8.8").status == .rateLimited)
        clock.advance(86_399)
        let restoredClient = FixtureHTTPClient()
        let restored = DBIPLocationService(client: restoredClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await restored.locate(ip: "1.1.1.1").status == .rateLimited)
        #expect(await restoredClient.calls == 0)
        clock.advance(2)
        let afterExpiry = DBIPLocationService(client: restoredClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await afterExpiry.locate(ip: "1.1.1.1").status == .available)
        #expect(await restoredClient.calls == 1)
    }

    @Test func geolocationRejectsMismatchedIPAndPreservesServiceErrors() async throws {
        let mismatch = FixtureHTTPClient(response: GeoHTTPResponse(status: 200, data: Data(#"{"ipAddress":"8.8.8.8","countryName":"US"}"#.utf8)))
        let mismatchService = DBIPLocationService(client: mismatch, defaults: nil)
        #expect(try await mismatchService.locate(ip: "1.1.1.1").status == .failed)
        let error = FixtureHTTPClient(response: GeoHTTPResponse(status: 403, data: Data(#"{"errorCode":"DENIED","error":"access denied"}"#.utf8)))
        let errorService = DBIPLocationService(client: error, defaults: nil)
        let result = try await errorService.locate(ip: "1.1.1.1")
        #expect(result.status == .failed)
        #expect(result.text.contains("access denied"))
    }

    @Test func cancellingLastGeolocationWaiterCancelsTransport() async throws {
        let client = FixtureHTTPClient(delay: .seconds(10))
        let service = DBIPLocationService(client: client, defaults: nil)
        let task = Task { try await service.locate(ip: "1.1.1.1") }
        for _ in 0..<100 {
            if await client.calls > 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        task.cancel()
        do { _ = try await task.value; Issue.record("Cancelled geolocation should throw") }
        catch is CancellationError { }
        catch { Issue.record("Unexpected error: \(error)") }
        for _ in 0..<100 {
            if await client.cancellations > 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(await client.cancellations == 1)
    }

    @Test func alreadyCancelledQueryDoesNotStartResolver() async {
        let resolver = CountingResolver()
        let engine = SystemDomainQueryEngine(resolver: resolver, router: FailingRouter(), locator: FixtureLocator())
        let gate = AsyncGate()
        let task = Task {
            await gate.wait()
            return try await engine.query(domain: "example.com")
        }
        task.cancel()
        await gate.open()
        _ = try? await task.value
        #expect(await resolver.calls == 0)
    }
}

private struct FixtureResolver: DNSAddressResolving {
    let snapshot: DNSAddressSnapshot
    func resolve(domain: String) async throws -> DNSAddressSnapshot { snapshot }
}
private actor CountingResolver: DNSAddressResolving {
    private(set) var calls = 0
    func resolve(domain: String) async throws -> DNSAddressSnapshot { calls += 1; return DNSAddressSnapshot(addresses: []) }
}
private struct FailingRouter: IPRouteLookingUp {
    func interface(for ip: String) async throws -> String { throw QueryFailure("无路由") }
}
private actor CountingRouter: IPRouteLookingUp {
    private var active = 0
    private(set) var maximum = 0
    func interface(for ip: String) async throws -> String {
        active += 1; maximum = max(maximum, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(5))
        return "en0"
    }
}
private struct FixtureLocator: IPLocating {
    func locate(ip: String) async throws -> IPLocationResult { IPLocationResult(text: "离线", status: .failed) }
}
private actor FixtureHTTPClient: GeoHTTPClient {
    private(set) var calls = 0
    private(set) var cancellations = 0
    let response: GeoHTTPResponse
    let delay: Duration
    init(response: GeoHTTPResponse = GeoHTTPResponse(status: 200, data: Data(#"{"ipAddress":"1.1.1.1","countryName":"Australia","stateProv":"Queensland","city":"South Brisbane"}"#.utf8)), delay: Duration = .zero) {
        self.response = response; self.delay = delay
    }
    func fetch(_ url: URL) async throws -> GeoHTTPResponse {
        calls += 1
        do { try await Task.sleep(for: delay) }
        catch { cancellations += 1; throw error }
        return response
    }
}
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var date: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}
private actor AsyncGate {
    var continuation: CheckedContinuation<Void, Never>?
    var isOpen = false
    func wait() async { if isOpen { return }; await withCheckedContinuation { continuation = $0 } }
    func open() { isOpen = true; continuation?.resume(); continuation = nil }
}
