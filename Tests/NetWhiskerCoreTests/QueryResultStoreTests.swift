import Foundation
import Testing
@testable import NetWhiskerCore

@MainActor
struct QueryResultStoreTests {
    private let queryKey = "domains.v1.queries.v1"
    private let savedDate = Date(timeIntervalSince1970: 1_720_000_000.125)

    private func withStore(_ body: (DomainStore, UserDefaults) throws -> Void) throws {
        let suite = "NetWhiskerQueryResultTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(DomainStore(defaults: defaults), defaults)
    }

    private func query(entry: DomainEntry = DomainEntry(domain: "example.com"), phase: QueryPhase = .succeeded,
                       resultDomain: String? = nil, elapsed: TimeInterval = 0.375,
                       queriedAt: Date? = Date(timeIntervalSince1970: 1_720_000_000.125)) -> SavedDomainQuery {
        SavedDomainQuery(entry: entry, phase: phase,
            result: DomainQueryResult(domain: resultDomain ?? entry.domain, addresses: [
                AddressResult(ip: "1.1.1.1", family: "IPv4", interface: "en0",
                    location: IPLocationResult(text: "澳大利亚 · 新南威尔士州 · 悉尼", status: .available)),
                AddressResult(ip: "2606:4700:4700::1111", family: "IPv6", interface: nil, routeError: "未找到可用路由",
                    location: IPLocationResult(text: "服务暂时限制访问", status: .rateLimited)),
                AddressResult(ip: "127.0.0.1", family: "IPv4", interface: "lo0",
                    location: IPLocationResult(text: "回环地址", status: .notPublic)),
                AddressResult(ip: "8.8.8.8", family: "IPv4", interface: "utun7",
                    location: IPLocationResult(text: "归属地查询超时", status: .failed))
            ], elapsed: elapsed, warnings: ["IPv6 响应稍晚", "配置中存在按域名解析器"]),
            queriedAt: queriedAt, dnsServers: ["127.0.0.1", "2001:4860:4860::8888"],
            configurationFingerprint: "persisted-resolver-and-network-fingerprint", isStale: true)
    }

    @Test func restoresAllResultFieldsFromANewStore() throws {
        try withStore { store, defaults in
            let original = query()
            try store.saveQueries([original])
            let restored = try #require(DomainStore(defaults: defaults).loadQueries().first)
            #expect(restored.entry == original.entry)
            #expect(restored.phase == .succeeded)
            #expect(restored.result == original.result)
            #expect(restored.queriedAt == savedDate)
            #expect(restored.dnsServers == original.dnsServers)
            #expect(restored.configurationFingerprint == original.configurationFingerprint)
            #expect(restored.isStale)
            #expect(restored.result?.addresses[1].routeError == "未找到可用路由")
            #expect(restored.result?.addresses[3].interface == "utun7")
        }
    }

    @Test func absentHistoryAndSavedEmptyHistoryStayEmpty() throws {
        try withStore { store, defaults in
            #expect(try store.loadQueries().isEmpty)
            #expect(defaults.object(forKey: queryKey) == nil)
            try store.saveQueries([query()])
            try store.saveQueries([])
            #expect(try DomainStore(defaults: defaults).loadQueries().isEmpty)
            #expect(defaults.data(forKey: queryKey) != nil)
        }
    }

    @Test func preservesFailureAndCancellationWithoutInventingResults() throws {
        try withStore { store, _ in
            let failure = SavedDomainQuery(entry: DomainEntry(domain: "failed.example"), phase: .failed("系统解析超时"),
                result: nil, queriedAt: nil, dnsServers: [], configurationFingerprint: nil, isStale: false)
            let cancellation = SavedDomainQuery(entry: DomainEntry(domain: "cancelled.example"), phase: .cancelled,
                result: nil, queriedAt: savedDate, dnsServers: ["127.0.0.1"], configurationFingerprint: nil, isStale: true)
            try store.saveQueries([failure, cancellation])
            let restored = try store.loadQueries()
            #expect(restored.map(\.phase) == [.failed("系统解析超时"), .cancelled])
            #expect(restored.allSatisfy { $0.result == nil && $0.configurationFingerprint == nil })
            #expect(restored[0].queriedAt == nil)
            #expect(restored[1].queriedAt == savedDate)
        }
    }

    @Test func savesOnlyTerminalPhases() throws {
        try withStore { store, _ in
            let records = [QueryPhase.idle, .queued, .running, .succeeded, .failed("失败"), .cancelled]
                .enumerated().map { index, phase in
                    query(entry: DomainEntry(domain: "record\(index).example"), phase: phase)
                }
            try store.saveQueries(records)
            let restored = try store.loadQueries()
            #expect(restored.map(\.entry.domain) == ["record3.example", "record4.example", "record5.example"])
            #expect(restored.map(\.phase) == [.succeeded, .failed("失败"), .cancelled])
            #expect(restored.allSatisfy { !$0.phase.isBusy })
        }
    }

    @Test(arguments: [QueryPhase.idle, .queued, .running])
    func rejectsNonterminalRecordsAlreadyOnDisk(_ phase: QueryPhase) throws {
        try withStore { store, defaults in
            let data = try JSONEncoder().encode([query(phase: phase)])
            defaults.set(data, forKey: queryKey)
            #expect(throws: DomainStoreError.self) { try store.loadQueries() }
            #expect(defaults.data(forKey: queryKey) == data)
        }
    }

    @Test func corruptAndUnexpectedPreferenceValuesAreLeftUntouched() throws {
        try withStore { store, defaults in
            let invalid = Data("{not-json}".utf8)
            defaults.set(invalid, forKey: queryKey)
            #expect(throws: DomainStoreError.self) { try store.loadQueries() }
            #expect(defaults.data(forKey: queryKey) == invalid)
            defaults.set("unexpected preference type", forKey: queryKey)
            #expect(throws: DomainStoreError.self) { try store.loadQueries() }
            #expect(defaults.string(forKey: queryKey) == "unexpected preference type")
        }
    }

    @Test(arguments: ["duplicate-id", "duplicate-domain", "domain-mismatch", "invalid-domain", "missing-result", "missing-time"])
    func rejectsIdentityAndResultMismatchWithoutReplacingPriorData(_ defect: String) throws {
        try withStore { store, defaults in
            let baseline = query()
            try store.saveQueries([baseline])
            let originalData = defaults.data(forKey: queryKey)
            let invalid: [SavedDomainQuery]
            switch defect {
            case "duplicate-id":
                invalid = [baseline, query(entry: DomainEntry(id: baseline.entry.id, domain: "other.example"))]
            case "duplicate-domain":
                invalid = [baseline, query(entry: DomainEntry(domain: baseline.entry.domain))]
            case "domain-mismatch":
                invalid = [query(resultDomain: "different.example")]
            case "invalid-domain":
                invalid = [query(entry: DomainEntry(domain: "https://example.com"))]
            case "missing-time":
                invalid = [query(queriedAt: nil)]
            default:
                invalid = [SavedDomainQuery(entry: baseline.entry, phase: .succeeded, result: nil,
                    queriedAt: savedDate, dnsServers: [], configurationFingerprint: nil, isStale: false)]
            }
            #expect(throws: DomainStoreError.self) { try store.saveQueries(invalid) }
            #expect(defaults.data(forKey: queryKey) == originalData)
            let invalidData = try JSONEncoder().encode(invalid)
            defaults.set(invalidData, forKey: queryKey)
            #expect(throws: DomainStoreError.self) { try store.loadQueries() }
            #expect(defaults.data(forKey: queryKey) == invalidData)
        }
    }

    @Test(arguments: [-1.0, Double.nan, Double.infinity, -Double.infinity])
    func rejectsInvalidElapsedBeforeWriting(_ elapsed: TimeInterval) throws {
        try withStore { store, defaults in
            try store.saveQueries([query()])
            let original = defaults.data(forKey: queryKey)
            #expect(throws: DomainStoreError.self) { try store.saveQueries([query(elapsed: elapsed)]) }
            #expect(defaults.data(forKey: queryKey) == original)
        }
    }

    @Test(arguments: [-1.0, Double.nan, Double.infinity, 253_402_300_800.0])
    func rejectsInvalidDatesBeforeWriting(_ seconds: TimeInterval) throws {
        try withStore { store, defaults in
            #expect(throws: DomainStoreError.self) {
                try store.saveQueries([query(queriedAt: Date(timeIntervalSince1970: seconds))])
            }
            #expect(defaults.object(forKey: queryKey) == nil)
        }
    }

    @Test func retainsFutureDatesAndLongDurationsIndependentOfCurrentClock() throws {
        try withStore { store, _ in
            let futureDate = Date(timeIntervalSince1970: 253_402_300_799)
            try store.saveQueries([query(elapsed: 10 * 24 * 60 * 60, queriedAt: futureDate)])
            let restored = try #require(store.loadQueries().first)
            #expect(restored.queriedAt == futureDate)
            #expect(restored.result?.elapsed == 864_000)
        }
    }

    @Test func separatesKeysAndDoesNotModifyDomainList() throws {
        try withStore { store, defaults in
            let domains = [DomainEntry(domain: "kept.example")]
            try store.save(domains)
            let other = DomainStore(defaults: defaults, key: "another-list")
            try store.saveQueries([query()])
            #expect(try other.loadQueries().isEmpty)
            try other.saveQueries([query(entry: DomainEntry(domain: "other.example"))])
            #expect(try store.loadQueries().map(\.entry.domain) == ["example.com"])
            #expect(try other.loadQueries().map(\.entry.domain) == ["other.example"])
            #expect(try store.load() == domains)
        }
    }

    @Test func separatesUserDefaultsSuites() throws {
        try withStore { first, _ in
            try withStore { second, _ in
                try first.saveQueries([query()])
                #expect(try second.loadQueries().isEmpty)
            }
        }
    }
}
