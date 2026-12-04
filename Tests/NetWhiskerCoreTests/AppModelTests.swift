import Foundation
import Testing
@testable import NetWhiskerCore

private actor ControlledQueryEngine: DomainQuerying {
    private var continuations: [Int: CheckedContinuation<DomainQueryResult, any Error>] = [:]
    private(set) var calls: [String] = []
    private(set) var maximumActive = 0
    private(set) var timeouts: [TimeInterval] = []

    func query(domain: String, dnsTimeout: TimeInterval) async throws -> DomainQueryResult {
        timeouts.append(dnsTimeout)
        return try await query(domain: domain)
    }

    // Deliberately ignores cancellation: verifies the model also guards against late callbacks.
    func query(domain: String) async throws -> DomainQueryResult {
        let index = calls.count
        calls.append(domain)
        return try await withCheckedThrowingContinuation { continuation in
            continuations[index] = continuation
            maximumActive = max(maximumActive, continuations.count)
        }
    }
    func succeed(_ index: Int, elapsed: TimeInterval = 1, addresses: [AddressResult] = [], warnings: [String] = []) {
        guard let continuation = continuations.removeValue(forKey: index) else { return }
        continuation.resume(returning: DomainQueryResult(domain: calls[index], addresses: addresses, elapsed: elapsed, warnings: warnings))
    }
    func fail(_ index: Int) {
        continuations.removeValue(forKey: index)?.resume(throwing: TestError.failed)
    }
    enum TestError: Error { case failed }
}

private actor ModelConfigurationProvider: DNSConfigurationProviding {
    private var snapshot: DNSConfigurationSnapshot
    private var readFails = false
    private var writeResult: DNSWriteResult?
    private var holdWrites = false
    private var writeContinuation: CheckedContinuation<DNSWriteResult, Never>?
    private(set) var reads = 0
    private(set) var writes = 0
    private(set) var writtenServiceID: String?
    init(server: String = "192.0.2.53") { snapshot = Self.makeSnapshot(server) }
    static func makeSnapshot(_ server: String) -> DNSConfigurationSnapshot {
        DNSConfigurationSnapshot(
            services: [NetworkServiceInfo(id: "service-1", name: "Wi-Fi", interfaceName: "en0")],
            resolvers: [DNSResolver(id: "default", nameservers: [server])])
    }
    func setServer(_ server: String) { snapshot = Self.makeSnapshot(server) }
    func setSnapshot(_ value: DNSConfigurationSnapshot) { snapshot = value }
    func setReadFailure(_ fails: Bool) { readFails = fails }
    func setWriteResult(_ result: DNSWriteResult) { writeResult = result }
    func pauseWrites() { holdWrites = true }
    func completeWrite() {
        writeContinuation?.resume(returning: DNSWriteResult(status: .applied, message: "已更新", snapshot: snapshot))
        writeContinuation = nil
    }
    func read() async throws -> DNSConfigurationSnapshot {
        reads += 1
        if readFails { throw ControlledQueryEngine.TestError.failed }
        return snapshot
    }
    func write(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        writes += 1
        writtenServiceID = serviceID
        if holdWrites { return await withCheckedContinuation { writeContinuation = $0 } }
        return writeResult ?? DNSWriteResult(status: .applied, message: "已更新", snapshot: snapshot)
    }
    func writePrimary(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        guard snapshot.primaryService?.id == serviceID else {
            return .init(status: .failed, message: DNSConfigurationError.primaryChanged.localizedDescription, snapshot: snapshot)
        }
        return await write(serviceID: serviceID, action: action)
    }

    func writeCurrentAdapter(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        guard snapshot.currentAdapterService?.id == serviceID else {
            return .init(status: .failed, message: "当前网卡已变化", snapshot: snapshot)
        }
        return await write(serviceID: serviceID, action: action)
    }

}

@MainActor
struct AppModelTests {
    private func withStore<T>(_ body: @MainActor (DomainStore, UserDefaults) async throws -> T) async throws -> T {
        let name = "NetWhiskerModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DomainStore(defaults: defaults)
        try store.save(["one.example", "two.example", "three.example"].map { DomainEntry(domain: $0) })
        return try await body(store, defaults)
    }
    private func eventually(_ predicate: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<400 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("异步状态未在两秒内达到预期", sourceLocation: sourceLocation)
        throw WaitError.timeout
    }
    private enum WaitError: Error { case timeout }

    @Test func querySettingsPersistAndApplyToOnlyNewDNSJobs() async throws {
        try await withStore { store, defaults in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store, moduleDefaults: defaults)
            #expect(model.dnsConcurrency == 3 && model.dnsTimeoutSeconds == 7)
            model.dnsConcurrency = 1
            model.dnsTimeoutSeconds = 3
            #expect(await engine.calls.isEmpty)
            model.queryAll()
            try await eventually { await engine.timeouts == [3] }
            model.dnsTimeoutSeconds = 15
            model.dnsConcurrency = 2
            try await eventually { await engine.timeouts == [3, 15] }
            model.dnsConcurrency = 1
            await engine.succeed(0)
            try await eventually { model.rows[0].phase == .succeeded }
            #expect(await engine.calls.count == 2)
            await engine.succeed(1)
            try await eventually { await engine.timeouts == [3, 15, 15] }
            await engine.succeed(2)
            try await eventually { !model.isQuerying }
            model.dnsConcurrency = 100
            model.dnsTimeoutSeconds = -5
            let next = AppModel(engine: engine, configurationProvider: provider, store: store, moduleDefaults: defaults)
            #expect(next.dnsConcurrency == 1 && next.dnsTimeoutSeconds == 15)
            #expect(await engine.calls.count == 3)
        }
    }

    @Test func disabledDNSModuleSurvivesRelaunchAndSkipsReadsQueriesAndWrites() async throws {
        try await withStore { store, defaults in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let first = AppModel(engine: engine, configurationProvider: provider, store: store, moduleDefaults: defaults)
            first.dnsEnabled = false
            let next = AppModel(engine: engine, configurationProvider: provider, store: store, moduleDefaults: defaults)
            #expect(!next.dnsEnabled)
            next.start()
            await next.refreshConfiguration()
            next.queryAll()
            await next.writeDNS(.automatic)
            #expect(await provider.reads == 0)
            #expect(await provider.writes == 0)
            #expect(await engine.calls.isEmpty)
            #expect(!next.isQuerying)
            next.dnsEnabled = true
            await next.refreshConfiguration()
            #expect(next.currentDNSServers == ["192.0.2.53"])
            #expect(await engine.calls.isEmpty)
            next.dnsEnabled = false
            #expect(next.configuration == nil)
        }
    }

    @Test func initializationAndConfigurationChangesNeverQuery() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            #expect(await engine.calls.isEmpty)
            #expect(await provider.writes == 0)
            await model.refreshConfiguration()
            await provider.setServer("198.51.100.53")
            await model.refreshConfiguration()
            #expect(await engine.calls.isEmpty)
            #expect(model.rows.allSatisfy { $0.phase == .idle })
            #expect(model.currentDNSServers == ["198.51.100.53"])
            #expect(await provider.writes == 0)
            await model.writeDNS(.loopback)
            #expect(await provider.writes == 1)
            #expect(await engine.calls.isEmpty)
        }
    }

    @Test func DNSSettingsCannotWriteToReplacementNetworkService() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            let previousServiceID = model.selectedServiceID
            #expect(previousServiceID == "service-1")
            // The previous selection is no longer valid after the network services change.
            await provider.setSnapshot(DNSConfigurationSnapshot(
                services: [NetworkServiceInfo(id: "service-2", name: "Ethernet", interfaceName: "en7")],
                resolvers: [DNSResolver(id: "default", nameservers: ["192.0.2.53"])]))
            await model.refreshConfiguration()
            #expect(model.selectedServiceID == "service-2")
            await model.writeDNS(.loopback, expectedServiceID: previousServiceID)
            #expect(await provider.writes == 0)
            #expect(model.writeMessage == "网络服务已变化，请重新打开 DNS 设置。")
            #expect(!model.isWriting)
            #expect(await engine.calls.isEmpty)
        }
    }

    @Test func primaryShortcutUsesLiveServiceWithoutChangingTheEditorSelection() async throws {
        try await withStore { store, _ in
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider, store: store)
            let services = [NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0"),
                            NetworkServiceInfo(id: "lan", name: "Ethernet", interfaceName: "en7")]
            func snapshot(_ id: String?) -> DNSConfigurationSnapshot {
                .init(services: services, resolvers: [], primaryServiceID: id)
            }
            await provider.setSnapshot(snapshot("wifi"))
            await model.refreshConfiguration()
            model.selectedServiceID = "lan"
            await model.writePrimaryDNS(.loopback, expectedServiceID: "wifi")
            #expect(await provider.writtenServiceID == "wifi" && model.selectedServiceID == "lan")
            await provider.setSnapshot(snapshot("lan"))
            await model.writePrimaryDNS(.automatic, expectedServiceID: "wifi")
            #expect(await provider.writes == 1 && model.configuration?.primaryService?.id == "lan")
            #expect(model.writeMessage == DNSConfigurationError.primaryChanged.localizedDescription)
            await model.writePrimaryDNS(.loopback, expectedServiceID: "wifi")
            #expect(await provider.writes == 1 && model.selectedServiceID == "lan")
            await provider.setSnapshot(snapshot(nil))
            await model.refreshConfiguration()
            await model.writePrimaryDNS(.loopback, expectedServiceID: "lan")
            #expect(await provider.writes == 1)
            model.dnsEnabled = false
            await model.writePrimaryDNS(.loopback, expectedServiceID: "lan")
            #expect(await provider.writes == 1)
        }
    }

    @Test func DNSMenuWritesOnlyCurrentAdapterAndKeepsEditorSelection() async throws {
        try await withStore { store, _ in
            let provider = ModelConfigurationProvider()
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            let wifi = NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0")
            let lan = NetworkServiceInfo(id: "lan", name: "Ethernet", interfaceName: "en7")
            func snapshot(currentID: String?) -> DNSConfigurationSnapshot {
                .init(services: [wifi, lan], resolvers: [], configurableServiceIDs: [wifi.id, lan.id],
                      currentAdapterServiceID: currentID)
            }
            await provider.setSnapshot(snapshot(currentID: wifi.id))
            await model.refreshConfiguration()
            model.selectedServiceID = lan.id

            await model.writeCurrentAdapterDNS(.ali, expectedServiceID: lan.id)
            #expect(await provider.writes == 0)

            await model.writeCurrentAdapterDNS(.ali, expectedServiceID: wifi.id)
            #expect(await provider.writes == 1)
            #expect(await provider.writtenServiceID == wifi.id)

            await provider.setSnapshot(snapshot(currentID: lan.id))
            await model.writeCurrentAdapterDNS(.cloudflare, expectedServiceID: wifi.id)
            #expect(await provider.writes == 1)
            #expect(model.configuration?.currentAdapterService?.id == lan.id)

            await provider.setSnapshot(snapshot(currentID: nil))
            await model.refreshConfiguration()
            await model.writeCurrentAdapterDNS(.automatic, expectedServiceID: lan.id)
            #expect(await provider.writes == 1)
            #expect(model.selectedServiceID == lan.id)
            #expect(await engine.calls.isEmpty)
        }
    }

    @Test func DNSSettingsCanWriteSelectedAdapter() async throws {
        try await withStore { store, _ in
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider, store: store)
            let wifi = NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0")
            let lan = NetworkServiceInfo(id: "lan", name: "Ethernet", interfaceName: "en7")
            await provider.setSnapshot(.init(services: [wifi, lan], resolvers: [], currentAdapterServiceID: wifi.id))
            await model.refreshConfiguration()
            #expect(model.selectedServiceID == wifi.id)
            model.selectedServiceID = lan.id
            await model.writeDNS(.loopback, expectedServiceID: lan.id)
            #expect(await provider.writes == 1)
            #expect(await provider.writtenServiceID == lan.id)
            #expect(model.writeMessage == "已更新")
        }
    }

    @Test func DNSSettingsCannotWriteMissingServiceEvenIfSelectionStillMatches() async throws {
        try await withStore { store, _ in
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            // Selection is public for UI binding; stale IDs must never bypass validation.
            model.selectedServiceID = "removed-service"
            await model.writeDNS(.automatic, expectedServiceID: "removed-service")
            #expect(await provider.writes == 0)
            #expect(model.writeMessage == "网络服务已变化，请重新打开 DNS 设置。")
        }
    }

    @Test func singleQueryDoesNotScanOtherRows() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: ModelConfigurationProvider(), store: store)
            let first = try #require(model.rows.first)
            model.query(first.id)
            try await eventually { await engine.calls.count == 1 }
            #expect(await engine.calls == [first.entry.domain])
            #expect(model.rows.dropFirst().allSatisfy { $0.phase == .idle })
            await engine.succeed(0)
            try await eventually { model.rows[0].phase == .succeeded }
        }
    }

    @Test func batchLimitsConcurrencyAndContinuesAfterFailure() async throws {
        try await withStore { store, _ in
            try store.save((0..<5).map { DomainEntry(domain: "host\($0).example.com") })
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: ModelConfigurationProvider(), store: store, concurrency: 2)
            model.queryAll()
            try await eventually { await engine.calls.count == 2 }
            #expect(model.rows.filter { $0.phase == .running }.count == 2)
            #expect(model.rows.filter { $0.phase == .queued }.count == 3)
            await engine.fail(0)
            try await eventually { await engine.calls.count == 3 }
            if case .failed = model.rows[0].phase {} else { Issue.record("失败项应独立展示错误") }
            await engine.succeed(1)
            try await eventually { await engine.calls.count == 4 }
            await engine.succeed(2)
            try await eventually { await engine.calls.count == 5 }
            await engine.succeed(3)
            await engine.succeed(4)
            try await eventually { !model.isQuerying }
            #expect(await engine.maximumActive == 2)
            #expect(model.rows.filter { $0.phase == .succeeded }.count == 4)
        }
    }

    @Test func cancelledRequestCannotOverwriteReplacementOrItsPersistedRecord() async throws {
        try await withStore { store, defaults in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store, concurrency: 2)
            let id = try #require(model.rows.first?.id)
            model.query(id)
            try await eventually { await engine.calls.count == 1 }
            model.query(id)
            try await eventually { await engine.calls.count == 2 }
            await engine.succeed(1, elapsed: 2)
            try await eventually { model.rows[0].result?.elapsed == 2 }
            let savedDate = model.rows[0].queriedAt
            await engine.succeed(0, elapsed: 99)
            // Both slots must become free before these two sentinels can start. This
            // guarantees the stale callback has actually passed through AppModel.
            model.query(model.rows[1].id)
            model.query(model.rows[2].id)
            try await eventually { await engine.calls.count == 4 }
            await engine.succeed(2)
            await engine.succeed(3)
            try await eventually { model.rows[1].phase == .succeeded && model.rows[2].phase == .succeeded }
            #expect(model.rows[0].result?.elapsed == 2)
            let restored = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                    store: DomainStore(defaults: defaults))
            #expect(restored.rows[0].result?.elapsed == 2)
            #expect(restored.rows[0].queriedAt == savedDate)
            #expect(restored.rows[0].phase == .succeeded)
        }
    }

    @Test func cancelAllRemovesQueuedWorkAndIgnoresLateResults() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: ModelConfigurationProvider(), store: store, concurrency: 1)
            model.queryAll()
            try await eventually { await engine.calls.count == 1 }
            model.cancelAll()
            #expect(!model.isQuerying)
            #expect(model.rows.allSatisfy { $0.phase == .cancelled })
            await engine.succeed(0)
            model.query(model.rows[1].id)
            try await eventually { await engine.calls.count == 2 }
            await engine.succeed(1)
            try await eventually { model.rows[1].phase == .succeeded }
            #expect(model.rows[0].result == nil)
            #expect(await engine.calls.count == 2)
        }
    }

    @Test func changedConfigurationMarksResultsStaleAndCancelsInflight() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            model.query(model.rows[0].id)
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0)
            try await eventually { model.rows[0].phase == .succeeded }
            #expect(!model.rows[0].isStale)
            await model.refreshConfiguration() // Same configuration with a new read time is not a change.
            #expect(!model.rows[0].isStale)
            model.query(model.rows[1].id)
            try await eventually { await engine.calls.count == 2 }
            await provider.setServer("203.0.113.53")
            await model.refreshConfiguration()
            #expect(model.rows[0].isStale)
            #expect(model.rows[0].dnsServers == ["192.0.2.53"])
            #expect(model.rows[1].phase == .cancelled)
            #expect(await engine.calls.count == 2)
            await engine.succeed(1)
            model.query(model.rows[2].id)
            try await eventually { await engine.calls.count == 3 }
            await engine.succeed(2)
            try await eventually { model.rows[2].phase == .succeeded }
            #expect(model.rows[1].result == nil)
        }
    }

    @Test(arguments: [false, true])
    func requeryRetainsPreviousResultThroughFailureCancellationAndRestart(batch: Bool) async throws {
        try await withStore { store, defaults in
            try store.save([DomainEntry(domain: "example.com")])
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store, concurrency: 1)
            await model.refreshConfiguration()
            let id = try #require(model.rows.first?.id)
            model.query(id)
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0, elapsed: 12)
            try await eventually { model.rows[0].phase == .succeeded }
            let original = model.rows[0]
            if batch { model.queryAll() } else { model.query(id) }
            #expect(model.rows[0].result == original.result)
            #expect(model.rows[0].queriedAt == original.queriedAt)
            #expect(model.rows[0].dnsServers == original.dnsServers)
            try await eventually { await engine.calls.count == 2 }
            let duringRefresh = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                         store: DomainStore(defaults: defaults))
            #expect(duringRefresh.rows[0].phase == .succeeded)
            #expect(duringRefresh.rows[0].result == original.result)
            #expect(duringRefresh.rows[0].queriedAt == original.queriedAt)
            await engine.fail(1)
            try await eventually { !model.isQuerying }
            if case .failed = model.rows[0].phase {} else { Issue.record("本次失败状态必须保留") }
            #expect(model.rows[0].result == original.result)
            #expect(model.rows[0].queriedAt == original.queriedAt)
            let afterFailure = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                        store: DomainStore(defaults: defaults))
            #expect(afterFailure.rows[0].phase == model.rows[0].phase)
            #expect(afterFailure.rows[0].result == original.result)
            #expect(afterFailure.rows[0].queriedAt == original.queriedAt)
            model.query(id)
            try await eventually { await engine.calls.count == 3 }
            let restartingAgain = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                           store: DomainStore(defaults: defaults))
            #expect(restartingAgain.rows[0].phase == afterFailure.rows[0].phase)
            model.cancel(id)
            #expect(model.rows[0].phase == .cancelled)
            #expect(model.rows[0].result == original.result)
            #expect(model.rows[0].queriedAt == original.queriedAt)
            await engine.succeed(2, elapsed: 99)
            // With one slot, the sentinel starts only after the cancelled callback settles.
            try model.saveDomain("sentinel.example.com")
            model.query(model.rows[1].id)
            try await eventually { await engine.calls.count == 4 }
            await engine.succeed(3)
            try await eventually { model.rows[1].phase == .succeeded }
            let afterCancel = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                       store: DomainStore(defaults: defaults))
            #expect(afterCancel.rows[0].phase == .cancelled)
            #expect(afterCancel.rows[0].result == original.result)
            #expect(afterCancel.rows[0].queriedAt == original.queriedAt)
            #expect(afterCancel.rows[0].dnsServers == original.dnsServers)
        }
    }

    @Test func completedQueryRestoresEveryAddressFieldWithoutAutomaticQueries() async throws {
        try await withStore { store, defaults in
            try store.save([DomainEntry(domain: "example.com")])
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            await provider.setSnapshot(DNSConfigurationSnapshot(
                services: [NetworkServiceInfo(id: "service-1", name: "Wi-Fi", interfaceName: "en0")],
                resolvers: [DNSResolver(id: "default", nameservers: ["192.0.2.53", "2001:db8::53"])]))
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            let id = try #require(model.rows.first?.id)
            let addresses = [
                AddressResult(ip: "8.8.8.8", family: "IPv4", interface: "en0",
                              location: IPLocationResult(text: "United States · California · Mountain View", status: .available)),
                AddressResult(ip: "2001:4860:4860::8888", family: "IPv6", interface: nil,
                              routeError: "未找到 IPv6 路由", location: IPLocationResult(text: "归属地服务限流", status: .rateLimited)),
                AddressResult(ip: "198.18.0.1", family: "IPv4", interface: "utun4",
                              location: IPLocationResult(text: "保留地址", status: .notPublic))
            ]
            model.query(id)
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0, elapsed: 1.234, addresses: addresses, warnings: ["IPv6 部分响应超时"])
            try await eventually { model.rows[0].phase == .succeeded }
            let saved = model.rows[0]
            let freshEngine = ControlledQueryEngine()
            let restored = AppModel(engine: freshEngine, configurationProvider: provider,
                                    store: DomainStore(defaults: defaults))
            #expect(restored.rows[0].id == id)
            #expect(restored.rows[0].phase == .succeeded)
            #expect(restored.rows[0].result == saved.result)
            #expect(restored.rows[0].result?.addresses == addresses)
            #expect(restored.rows[0].result?.addresses.map(\.browserLeaksURL) == addresses.map(\.browserLeaksURL))
            #expect(restored.rows[0].queriedAt == saved.queriedAt)
            #expect(restored.rows[0].dnsServers == ["192.0.2.53", "2001:db8::53"])
            #expect(restored.rows[0].isStale == saved.isStale)
            #expect(await freshEngine.calls.isEmpty)
            await restored.refreshConfiguration()
            #expect(!restored.rows[0].isStale)
            #expect(await freshEngine.calls.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func firstConfigurationAfterRestartChecksSavedNetworkFingerprint(changed: Bool) async throws {
        try await withStore { store, defaults in
            try store.save([DomainEntry(domain: "example.com")])
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            model.query(model.rows[0].id)
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0)
            try await eventually { model.rows[0].phase == .succeeded }
            if changed { await provider.setServer("203.0.113.53") }
            let freshEngine = ControlledQueryEngine()
            let restored = AppModel(engine: freshEngine, configurationProvider: provider,
                                    store: DomainStore(defaults: defaults))
            await restored.refreshConfiguration()
            #expect(restored.rows[0].isStale == changed)
            #expect(restored.rows[0].dnsServers == ["192.0.2.53"])
            #expect(await freshEngine.calls.isEmpty)
            let restoredAgain = AppModel(engine: freshEngine, configurationProvider: provider,
                                         store: DomainStore(defaults: defaults))
            #expect(restoredAgain.rows[0].isStale == changed)
        }
    }

    @Test func queryAllKeepsOldResultsForRunningQueuedFailedAndCancelledRows() async throws {
        try await withStore { store, defaults in
            try store.save((0..<3).map { DomainEntry(domain: "host\($0).example.com") })
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store, concurrency: 1)
            await model.refreshConfiguration()
            model.queryAll()
            for index in 0..<3 {
                try await eventually { await engine.calls.count == index + 1 }
                await engine.succeed(index, elapsed: Double(index + 1))
            }
            try await eventually { !model.isQuerying }
            let originals = model.rows
            model.queryAll()
            try await eventually { await engine.calls.count == 4 }
            #expect(model.rows[0].phase == .running)
            #expect(model.rows.dropFirst().allSatisfy { $0.phase == .queued })
            #expect(model.rows.map(\.result) == originals.map(\.result))
            #expect(model.rows.map(\.queriedAt) == originals.map(\.queriedAt))
            await engine.succeed(3, elapsed: 11)
            try await eventually { await engine.calls.count == 5 }
            let midBatch = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                    store: DomainStore(defaults: defaults))
            #expect(midBatch.rows.map { $0.result?.elapsed } == [11, 2, 3])
            #expect(midBatch.rows.allSatisfy { $0.phase == .succeeded })
            #expect(midBatch.rows[1].queriedAt == originals[1].queriedAt)
            #expect(midBatch.rows[2].queriedAt == originals[2].queriedAt)
            await engine.fail(4)
            try await eventually { await engine.calls.count == 6 }
            model.cancelAll()
            #expect(model.rows[1].result == originals[1].result)
            #expect(model.rows[2].result == originals[2].result)
            let beforeLate = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                      store: DomainStore(defaults: defaults))
            #expect(beforeLate.rows[1].phase == model.rows[1].phase)
            #expect(beforeLate.rows[2].phase == .cancelled)
            await engine.succeed(5, elapsed: 99)
            model.query(model.rows[0].id)
            try await eventually { await engine.calls.count == 7 }
            await engine.succeed(6, elapsed: 12)
            try await eventually { model.rows[0].phase == .succeeded }
            let afterLate = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                     store: DomainStore(defaults: defaults))
            #expect(afterLate.rows.map { $0.result?.elapsed } == [12, 2, 3])
            #expect(afterLate.rows[1].phase == beforeLate.rows[1].phase)
            #expect(afterLate.rows[2].phase == .cancelled)
            #expect(afterLate.rows[1].queriedAt == originals[1].queriedAt)
            #expect(afterLate.rows[2].queriedAt == originals[2].queriedAt)
        }
    }

    @Test func unchangedDomainPreservesResultsButRenameAndDeletionRemoveThem() async throws {
        try await withStore { store, defaults in
            try store.save([DomainEntry(domain: "example.com"), DomainEntry(domain: "github.com")])
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store, concurrency: 1)
            await model.refreshConfiguration()
            model.queryAll()
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0, elapsed: 1)
            try await eventually { await engine.calls.count == 2 }
            await engine.succeed(1, elapsed: 2)
            try await eventually { !model.isQuerying }
            let originals = model.rows
            try model.saveDomain(" EXAMPLE.COM. ", id: originals[0].id)
            #expect(model.rows[0].result == originals[0].result)
            #expect(model.rows[0].queriedAt == originals[0].queriedAt)
            let sameName = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                    store: DomainStore(defaults: defaults))
            #expect(sameName.rows[0].result == originals[0].result)
            try model.saveDomain("example.org", id: originals[0].id)
            let renamed = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                   store: DomainStore(defaults: defaults))
            #expect(renamed.rows[0].entry.domain == "example.org")
            #expect(renamed.rows[0].phase == .idle)
            #expect(renamed.rows[0].result == nil)
            #expect(renamed.rows[0].queriedAt == nil)
            #expect(renamed.rows[1].result == originals[1].result)
            model.delete(originals[1].id)
            try model.saveDomain("github.com")
            let recreated = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider,
                                     store: DomainStore(defaults: defaults))
            #expect(recreated.rows[1].id != originals[1].id)
            #expect(recreated.rows[1].phase == .idle)
            #expect(recreated.rows[1].result == nil)
            #expect(recreated.rows[1].queriedAt == nil)
            #expect(await engine.calls.count == 2)
        }
    }

    @Test func failedConfigurationRefreshInvalidatesOldSnapshotAndQueries() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            model.query(model.rows[0].id)
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0)
            try await eventually { model.rows[0].phase == .succeeded }
            model.query(model.rows[1].id)
            try await eventually { await engine.calls.count == 2 }
            await provider.setReadFailure(true)
            await model.refreshConfiguration()
            #expect(model.configuration == nil)
            #expect(model.configurationError != nil)
            #expect(model.currentDNSServers.isEmpty)
            #expect(model.rows[0].isStale)
            #expect(model.rows[1].phase == .cancelled)
            await model.writeDNS(.loopback)
            #expect(await provider.writes == 0)
            await engine.succeed(1)
            // A manual query may still resolve, but cannot claim the obsolete DNS snapshot.
            model.query(model.rows[2].id)
            try await eventually { await engine.calls.count == 3 }
            await engine.succeed(2)
            try await eventually { model.rows[2].phase == .succeeded }
            #expect(model.rows[2].dnsServers.isEmpty)
            #expect(model.rows[1].result == nil)
            await provider.setReadFailure(false)
            await provider.setServer("203.0.113.53")
            await model.refreshConfiguration()
            #expect(model.configurationError == nil)
            #expect(model.currentDNSServers == ["203.0.113.53"])
            #expect(await engine.calls.count == 3)
        }
    }

    @Test func successfulWriteReadbackClearsInterveningReadError() async throws {
        try await withStore { store, _ in
            let provider = ModelConfigurationProvider()
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            await provider.pauseWrites()
            let write = Task { await model.writeDNS(.loopback) }
            try await eventually { await provider.writes == 1 }
            await provider.setReadFailure(true)
            await model.refreshConfiguration()
            #expect(model.configurationError != nil)
            #expect(model.configuration == nil)
            await provider.completeWrite()
            await write.value
            #expect(model.configurationError == nil)
            #expect(model.configuration != nil)
            #expect(!model.isWriting)
            #expect(await engine.calls.isEmpty)
        }
    }

    @Test(arguments: [DNSWriteStatus.savedButNotApplied, .verificationFailed])
    func failedWriteReadbackDoesNotKeepOldSnapshot(status: DNSWriteStatus) async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            model.query(model.rows[0].id)
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0)
            try await eventually { model.rows[0].phase == .succeeded }
            model.query(model.rows[1].id)
            try await eventually { await engine.calls.count == 2 }
            await provider.setWriteResult(DNSWriteResult(status: status, message: "回读失败"))
            await model.writeDNS(.loopback)
            #expect(model.configuration == nil)
            #expect(model.configurationError != nil)
            #expect(model.rows[0].isStale)
            #expect(model.rows[1].phase == .cancelled)
            model.clearWriteMessage()
            #expect(model.configurationError != nil)
            await model.writeDNS(.automatic)
            #expect(await provider.writes == 1)
            await engine.succeed(1)
            model.query(model.rows[2].id)
            try await eventually { await engine.calls.count == 3 }
            await engine.succeed(2)
            try await eventually { model.rows[2].phase == .succeeded }
            #expect(model.rows[2].dnsServers.isEmpty)
            #expect(model.rows[1].result == nil)
        }
    }

    @Test func deletedEditTargetCannotBecomeANewDomain() async throws {
        try await withStore { store, defaults in
            let original = DomainEntry(domain: "example.com")
            let retained = DomainEntry(domain: "github.com")
            try store.save([original, retained])
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: ModelConfigurationProvider(), store: store)
            // A draft retains its target UUID while the row is deleted elsewhere.
            let draftTarget = original.id
            model.delete(draftTarget)
            do {
                try model.saveDomain("example.org", id: draftTarget)
                Issue.record("已删除的编辑目标必须报错，不能自动作为新增保存")
            } catch DomainStoreError.missing {
                // Expected: the draft stays in the editor for explicit cancellation.
            }
            #expect(model.rows.map(\.entry) == [retained])
            #expect(try DomainStore(defaults: defaults).load() == [retained])
            #expect(await engine.calls.isEmpty)
            // Only an explicit create operation can add the replacement value.
            try model.saveDomain("example.org")
            #expect(model.rows.map(\.entry.domain) == ["github.com", "example.org"])
            #expect(model.rows.last?.id != draftTarget)
        }
    }

    @Test func editingAndDeletingPersistAndInvalidateInflightResults() async throws {
        try await withStore { store, defaults in
            try store.save([DomainEntry(domain: "example.com")])
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: ModelConfigurationProvider(), store: store)
            let id = try #require(model.rows.first?.id)
            model.query(id)
            try await eventually { await engine.calls.count == 1 }
            try model.saveDomain("EXAMPLE.ORG.", id: id)
            #expect(model.rows[0].entry.domain == "example.org")
            #expect(model.rows[0].phase == .idle)
            await engine.succeed(0)
            try model.saveDomain("github.com")
            model.query(model.rows[1].id)
            try await eventually { await engine.calls.count == 2 }
            model.delete(model.rows[1].id)
            await engine.succeed(1)
            #expect(try DomainStore(defaults: defaults).load().map(\.domain) == ["example.org"])
            #expect(throws: DomainStoreError.self) { try model.saveDomain("EXAMPLE.ORG") }
            model.delete(id)
            #expect(try DomainStore(defaults: defaults).load().isEmpty)
            #expect(model.rows.isEmpty)
        }
    }
}
