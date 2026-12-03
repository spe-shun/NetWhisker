import Foundation
import Testing
@testable import NetWhiskerCore

struct AccountIPLocationTests {
    @Test func proxycheckUsesV3AccountAndSharesCachedLocation() async throws {
        let client = AccountFixtureClient(response: proxycheckResponse, delay: .milliseconds(20))
        let fallback = AccountFallback()
        let service = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-proxy-key"), client: client, defaults: nil, unauthenticated: fallback)
        async let first = service.locate(ip: "8.8.8.8")
        async let second = service.locate(ip: "8.8.8.8")
        let results = try await [first, second]
        #expect(results.allSatisfy { $0.text == "United States · California · Mountain View" && $0.status == .available })
        _ = try await service.locate(ip: "8.8.8.8")
        #expect(await client.calls == 1)
        let request = try #require(await client.requests.first)
        #expect(request.url?.host == "proxycheck.io")
        #expect(request.url?.path == "/v3/8.8.8.8")
        let items = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first(where: { $0.name == "key" })?.value == "synthetic-proxy-key")
        #expect(items?.first(where: { $0.name == "tag" })?.value == "0")
        #expect(await fallback.calls == 0)
    }
    @Test func publishedAlternativeLocationNamesAndWarningRemainSuccessful() async throws {
        let response = GeoHTTPResponse(status: 200, data: Data(#"{"status":"warning","message":"near daily limit","8.8.8.8":{"location":{"country":"United States","region":"California","city":"Mountain View"}}}"#.utf8))
        let service = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-key"), client: AccountFixtureClient(response: response), defaults: nil)
        #expect(try await service.locate(ip: "8.8.8.8").status == .available)
    }
    @Test func runningServicePicksUpSavedReplacedAndRemovedFileCredentials() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NetWhisker.accounts." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocationCredentialStore(directory: directory)
        let client = AccountFixtureClient(response: proxycheckResponse)
        let fallback = AccountFallback()
        let service = SystemIPLocationService(credentials: store, client: client, defaults: nil, unauthenticated: fallback)
        for (index, key) in ["fixture-first", "fixture-second"].enumerated() {
            try store.setCredential(key, for: .proxycheck)
            #expect(await client.calls == index)
            #expect(await fallback.calls == 0)
            #expect(try await service.locate(ip: "8.8.8.8").status == .available)
            #expect(await client.calls == index + 1)
            let url = try #require(await client.requests.last?.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            #expect(items?.first(where: { $0.name == "key" })?.value == key)
        }
        try store.setCredential(nil, for: .proxycheck)
        #expect(await client.calls == 2)
        #expect(await fallback.calls == 0)
        #expect(try await service.locate(ip: "8.8.8.8").text == "test fallback")
        #expect(await client.calls == 2)
        #expect(await fallback.calls == 1)
    }

    @Test func noCredentialsUsesDBIPButReadErrorsDoNot() async throws {
        let fallback = AccountFallback()
        let client = AccountFixtureClient(response: proxycheckResponse)
        let absent = SystemIPLocationService(credentials: AccountCredentials(), client: client, defaults: nil, unauthenticated: fallback)
        #expect(try await absent.locate(ip: "8.8.8.8").text == "test fallback")
        let denied = SystemIPLocationService(credentials: AccountCredentials(denied: true), client: client, defaults: nil, unauthenticated: fallback)
        let result = try await denied.locate(ip: "8.8.8.8")
        #expect(result.status == .failed)
        #expect(result.text.contains("本机 IP 归属地凭据文件"))
        #expect(await fallback.calls == 1)
        #expect(await client.calls == 0)
    }
    @Test func privateIPsDoNotReadCredentialsOrRequest() async throws {
        let client = AccountFixtureClient(response: proxycheckResponse)
        let fallback = AccountFallback()
        let service = SystemIPLocationService(credentials: AccountCredentials(denied: true), client: client, defaults: nil, unauthenticated: fallback)
        #expect(try await service.locate(ip: "198.18.0.1").status == .notPublic)
        #expect(await client.calls == 0)
        #expect(await fallback.calls == 0)
    }
    @Test func primaryFailureNeverFallsBackToUnauthenticatedService() async throws {
        let fallback = AccountFallback()
        let client = AccountFixtureClient(response: .init(status: 403, data: Data(#"{"message":"synthetic-secret"}"#.utf8)))
        let service = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-secret"), client: client, defaults: nil, unauthenticated: fallback)
        let result = try await service.locate(ip: "8.8.8.8")
        #expect(result.status == .failed)
        #expect(result.text.contains("403"))
        #expect(!result.text.contains("synthetic-secret"))
        #expect(await fallback.calls == 0)
    }
    @Test func rejectedAccountsPointToSettingsWithoutQuotingRemoteDetails() async throws {
        for provider in LocationAccountProvider.allCases {
            for statusCode in [200, 401, 403] {
                let response = GeoHTTPResponse(status: statusCode, data: Data(#"{"status":"denied","error":"invalid token synthetic-secret at https://example.test"}"#.utf8))
                let client = AccountFixtureClient(response: response)
                let account = provider == .proxycheck ? AccountCredentials(primary: "synthetic-secret") : AccountCredentials(secondary: "synthetic-secret")
                let service = SystemIPLocationService(credentials: account, client: client, defaults: nil)
                let result = try await service.locate(ip: "8.8.8.8")
                #expect(result.status == .failed)
                #expect(result.text.contains(provider.displayName))
                #expect(result.text.contains("设置 → IP 归属地"))
                #expect(!result.text.contains("synthetic-secret") && !result.text.contains("https:"))
            }
        }
    }

    @Test func deniedAccountWithExplicitQuotaErrorRemainsRateLimited() async throws {
        let client = AccountFixtureClient(response: .init(status: 403, data: Data(#"{"error":{"title":"Rate limit exceeded","message":"synthetic-secret"}}"#.utf8)))
        let service = SystemIPLocationService(credentials: AccountCredentials(secondary: "synthetic-secret"), client: client, defaults: nil)
        let result = try await service.locate(ip: "8.8.8.8")
        #expect(result.status == .rateLimited)
        #expect(!result.text.contains("synthetic-secret"))
    }

    @Test func transportErrorsNeverRevealAuthenticatedURL() async throws {
        let client = AccountFixtureClient(response: proxycheckResponse, fail: true)
        let service = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-secret"), client: client, defaults: nil)
        let result = try await service.locate(ip: "8.8.8.8")
        #expect(result.status == .failed)
        #expect(!result.text.contains("synthetic-secret"))
        #expect(!result.text.contains("https://"))
    }
    @Test func IPinfoIsCountryOnlyAndUsesBearerHeader() async throws {
        let response = GeoHTTPResponse(status: 200, data: Data(#"{"ip":"8.8.8.8","country":"United States","country_code":"US","asn":"AS15169"}"#.utf8))
        let client = AccountFixtureClient(response: response)
        let service = SystemIPLocationService(credentials: AccountCredentials(secondary: "synthetic-token"), client: client, defaults: nil)
        let result = try await service.locate(ip: "8.8.8.8")
        #expect(result.text == "United States（IPinfo Lite）")
        let request = try #require(await client.requests.first)
        #expect(request.url?.host == "api.ipinfo.io")
        #expect(request.url?.query == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-token")
    }
    @Test func accountCooldownPersistsAndDoesNotLeakIntoOtherAccounts() async throws {
        let suite = "NetWhiskerTest.AccountLimit.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let clock = AccountClock()
        let limitedClient = AccountFixtureClient(response: .init(status: 429, data: Data(), retryAfter: 90_000))
        let first = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-key-A"), client: limitedClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await first.locate(ip: "8.8.8.8").status == .rateLimited)
        let validClient = AccountFixtureClient(response: proxycheckResponse)
        let restored = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-key-A"), client: validClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await restored.locate(ip: "8.8.8.8").status == .rateLimited)
        #expect(await validClient.calls == 0)
        let other = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-key-B"), client: validClient, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await other.locate(ip: "8.8.8.8").status == .available)
        clock.advance(86_401)
        #expect(try await restored.locate(ip: "8.8.8.8").status == .available)
        #expect(await validClient.calls == 2)
    }
    @Test func accountLocationCachePersistsAndExpiresAfter24Hours() async throws {
        let suite = "NetWhiskerTest.AccountCache.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let clock = AccountClock()
        let client = AccountFixtureClient(response: proxycheckResponse)
        let first = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-key"), client: client, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        _ = try await first.locate(ip: "8.8.8.8")
        let restored = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-key"), client: client, defaults: UserDefaults(suiteName: suite), now: { clock.date })
        #expect(try await restored.locate(ip: "8.8.8.8").status == .available)
        #expect(await client.calls == 1)
        clock.advance(86_401)
        _ = try await restored.locate(ip: "8.8.8.8")
        #expect(await client.calls == 2)
    }
    @Test func cancelledAccountLookupCancelsTransport() async throws {
        let client = AccountFixtureClient(response: proxycheckResponse, delay: .seconds(10))
        let service = SystemIPLocationService(credentials: AccountCredentials(primary: "synthetic-key"), client: client, defaults: nil)
        let task = Task { try await service.locate(ip: "8.8.8.8") }
        for _ in 0..<100 { if await client.calls > 0 { break }; try await Task.sleep(for: .milliseconds(2)) }
        task.cancel()
        do { _ = try await task.value; Issue.record("Expected cancellation") } catch is CancellationError {} catch { Issue.record("Unexpected error") }
        for _ in 0..<100 { if await client.cancellations > 0 { break }; try await Task.sleep(for: .milliseconds(2)) }
        #expect(await client.cancellations == 1)
    }
    private var proxycheckResponse: GeoHTTPResponse { .init(status: 200, data: Data(#"{"status":"ok","8.8.8.8":{"location":{"country_name":"United States","region_name":"California","city_name":"Mountain View"}}}"#.utf8)) }
}

private struct AccountCredentials: LocationCredentialProviding {
    var primary: String? = nil
    var secondary: String? = nil
    var denied = false
    func credential(for provider: LocationAccountProvider) throws -> String? {
        if denied { throw QueryFailure("synthetic-secret must not escape") }
        return provider == .proxycheck ? primary : secondary
    }
}
private actor AccountFallback: IPLocating {
    private(set) var calls = 0
    func locate(ip: String) async throws -> IPLocationResult { calls += 1; return .init(text: "test fallback", status: .available) }
}
private actor AccountFixtureClient: AccountGeoHTTPClient {
    let response: GeoHTTPResponse
    let delay: Duration
    let fail: Bool
    private(set) var calls = 0
    private(set) var cancellations = 0
    private(set) var requests: [URLRequest] = []
    init(response: GeoHTTPResponse, delay: Duration = .zero, fail: Bool = false) { self.response = response; self.delay = delay; self.fail = fail }
    func fetch(_ request: URLRequest) async throws -> GeoHTTPResponse {
        calls += 1; requests.append(request)
        do { try await Task.sleep(for: delay) } catch { cancellations += 1; throw error }
        if fail { throw NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [NSLocalizedDescriptionKey: request.url?.absoluteString ?? ""]) }
        return response
    }
}
private final class AccountClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var date: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}
