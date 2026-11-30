import Foundation
import Testing
@testable import DNSViewerCore

private actor ControlledQueryEngine: DomainQuerying {
    private var continuations: [Int: CheckedContinuation<DomainQueryResult, any Error>] = [:]
    private(set) var calls: [String] = []
    private(set) var maximumActive = 0

    // Deliberately ignores cancellation: verifies the model also guards against late callbacks.
    func query(domain: String) async throws -> DomainQueryResult {
        let index = calls.count
        calls.append(domain)
        return try await withCheckedThrowingContinuation { continuation in
            continuations[index] = continuation
            maximumActive = max(maximumActive, continuations.count)
        }
    }
    func succeed(_ index: Int, elapsed: TimeInterval = 1) {
        guard let continuation = continuations.removeValue(forKey: index) else { return }
        continuation.resume(returning: DomainQueryResult(domain: calls[index], addresses: [], elapsed: elapsed, warnings: []))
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
        if holdWrites { return await withCheckedContinuation { writeContinuation = $0 } }
        return writeResult ?? DNSWriteResult(status: .applied, message: "已更新", snapshot: snapshot)
    }
}

@MainActor
struct AppModelTests {
    private func withStore<T>(_ body: @MainActor (DomainStore, UserDefaults) async throws -> T) async throws -> T {
        let name = "DNSViewerModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        return try await body(DomainStore(defaults: defaults), defaults)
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

    @Test func DNSMenuCannotWriteToReplacementNetworkService() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: engine, configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            let menuServiceID = model.selectedServiceID
            #expect(menuServiceID == "service-1")
            // The menu still displays Wi-Fi while a network update selects a new service.
            await provider.setSnapshot(DNSConfigurationSnapshot(
                services: [NetworkServiceInfo(id: "service-2", name: "Ethernet", interfaceName: "en7")],
                resolvers: [DNSResolver(id: "default", nameservers: ["192.0.2.53"])]))
            await model.refreshConfiguration()
            #expect(model.selectedServiceID == "service-2")
            await model.writeDNS(.loopback, expectedServiceID: menuServiceID)
            #expect(await provider.writes == 0)
            #expect(model.writeMessage == "网络服务已变化，请重新打开 DNS 设置。")
            #expect(!model.isWriting)
            #expect(await engine.calls.isEmpty)
        }
    }

    @Test func DNSMenuWithMatchingServiceCanWrite() async throws {
        try await withStore { store, _ in
            let provider = ModelConfigurationProvider()
            let model = AppModel(engine: ControlledQueryEngine(), configurationProvider: provider, store: store)
            await model.refreshConfiguration()
            await model.writeDNS(.loopback, expectedServiceID: model.selectedServiceID)
            #expect(await provider.writes == 1)
            #expect(model.writeMessage == "已更新")
        }
    }

    @Test func DNSMenuCannotWriteMissingServiceEvenIfSelectionStillMatches() async throws {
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

    @Test func cancelledRequestCannotOverwriteReplacement() async throws {
        try await withStore { store, _ in
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: ModelConfigurationProvider(), store: store, concurrency: 2)
            let id = try #require(model.rows.first?.id)
            model.query(id)
            try await eventually { await engine.calls.count == 1 }
            model.query(id)
            try await eventually { await engine.calls.count == 2 }
            await engine.succeed(1, elapsed: 2)
            try await eventually { model.rows[0].result?.elapsed == 2 }
            await engine.succeed(0, elapsed: 99)
            // Pump an independent completion after the stale completion to settle the main actor.
            model.query(model.rows[1].id)
            try await eventually { await engine.calls.count == 3 }
            await engine.succeed(2)
            try await eventually { model.rows[1].phase == .succeeded }
            #expect(model.rows[0].result?.elapsed == 2)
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
    func requeryClearsPreviousResultBeforeFailureOrCancellation(batch: Bool) async throws {
        try await withStore { store, _ in
            try store.save([DomainEntry(domain: "example.com")])
            let engine = ControlledQueryEngine()
            let model = AppModel(engine: engine, configurationProvider: ModelConfigurationProvider(), store: store)
            await model.refreshConfiguration()
            let id = try #require(model.rows.first?.id)
            model.query(id)
            try await eventually { await engine.calls.count == 1 }
            await engine.succeed(0)
            try await eventually { model.rows[0].phase == .succeeded }
            #expect(model.rows[0].result != nil)
            #expect(model.rows[0].queriedAt != nil)
            #expect(!model.rows[0].dnsServers.isEmpty)
            if batch { model.queryAll() } else { model.query(id) }
            #expect(model.rows[0].result == nil)
            #expect(model.rows[0].queriedAt == nil)
            #expect(model.rows[0].dnsServers.isEmpty)
            try await eventually { await engine.calls.count == 2 }
            await engine.fail(1)
            try await eventually { !model.isQuerying }
            #expect(model.rows[0].result == nil)
            model.query(id)
            try await eventually { await engine.calls.count == 3 }
            model.cancel(id)
            await engine.succeed(2)
            #expect(model.rows[0].phase == .cancelled)
            #expect(model.rows[0].result == nil)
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
