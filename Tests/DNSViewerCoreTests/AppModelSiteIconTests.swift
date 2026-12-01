import Foundation
import Testing
@testable import DNSViewerCore

private actor ControlledSiteIcons: SiteIconLoading {
    enum Kind: Equatable, Sendable { case cache, fetch, refresh }
    struct Call: Equatable, Sendable { let kind: Kind; let domain: String }
    private(set) var calls: [Call] = []
    private(set) var returned = Set<Int>()
    private var cacheWaiters: [Int: CheckedContinuation<Data?, Never>] = [:]
    private var networkWaiters: [Int: CheckedContinuation<Data?, any Error>] = [:]

    // Cancellation is deliberately ignored to exercise the model's generation guard.
    func cachedIcon(for domain: String) async -> Data? {
        let index = calls.count
        calls.append(Call(kind: .cache, domain: domain))
        let data = await withCheckedContinuation { cacheWaiters[index] = $0 }
        returned.insert(index)
        return data
    }
    func icon(for domain: String) async throws -> Data? { try await request(.fetch, domain: domain) }
    func refreshIcon(for domain: String) async throws -> Data? { try await request(.refresh, domain: domain) }
    private func request(_ kind: Kind, domain: String) async throws -> Data? {
        let index = calls.count
        calls.append(Call(kind: kind, domain: domain))
        defer { returned.insert(index) }
        return try await withCheckedThrowingContinuation { networkWaiters[index] = $0 }
    }
    func finish(_ index: Int, data: Data?) {
        cacheWaiters.removeValue(forKey: index)?.resume(returning: data)
        networkWaiters.removeValue(forKey: index)?.resume(returning: data)
    }
    func fail(_ index: Int) {
        networkWaiters.removeValue(forKey: index)?.resume(throwing: Failure.request)
    }
    private enum Failure: Error { case request }
}

private actor IconTestQueries: DomainQuerying {
    private(set) var calls: [String] = []
    func query(domain: String) async throws -> DomainQueryResult {
        calls.append(domain)
        return DomainQueryResult(domain: domain, addresses: [
            AddressResult(ip: "8.8.8.8", family: "IPv4", interface: "en0",
                          location: IPLocationResult(text: "已有归属地", status: .available))
        ], elapsed: 1.25)
    }
}

private struct IconTestConfiguration: DNSConfigurationProviding {
    func read() async throws -> DNSConfigurationSnapshot {
        DNSConfigurationSnapshot(services: [NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0")],
                                 resolvers: [DNSResolver(id: "default", nameservers: ["192.0.2.53"])])
    }
    func write(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        Issue.record("图标生命周期测试不能调用 DNS 写入")
        return DNSWriteResult(status: .failed, message: "不应写入")
    }
}

@MainActor
struct AppModelSiteIconTests {
    private func withStore(_ body: @MainActor (DomainStore, UserDefaults) async throws -> Void) async throws {
        let name = "DNSViewerIconModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(DomainStore(defaults: defaults), defaults)
    }
    private func eventually(_ predicate: @MainActor () async -> Bool,
                            sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<400 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("图标异步状态未在两秒内达到预期", sourceLocation: sourceLocation)
        throw WaitError.timeout
    }
    private func settleReturnedCallback(_ loader: ControlledSiteIcons, index: Int) async throws {
        try await eventually { await loader.returned.contains(index) }
        // Let the main-actor task consume the result after the loader has returned.
        try await Task.sleep(for: .milliseconds(20))
    }
    private enum WaitError: Error { case timeout }

    @Test func initialDefaultDomainsFetchOnceAndRelaunchOnlyReadsCache() async throws {
        try await withStore { store, defaults in
            let firstLoader = ControlledSiteIcons()
            let queries = IconTestQueries()
            let model = AppModel(engine: queries, configurationProvider: IconTestConfiguration(),
                                 store: store, iconLoader: firstLoader)
            let count = DomainStore.defaultDomains.count
            try await eventually { await firstLoader.calls.count == count }
            let firstCalls = await firstLoader.calls
            #expect(firstCalls.allSatisfy { $0.kind == .fetch })
            #expect(Set(firstCalls.map(\.domain)) == Set(DomainStore.defaultDomains))
            for index in firstCalls.indices { await firstLoader.finish(index, data: Data([1])) }
            try await eventually { model.rows.allSatisfy { !$0.isLoadingIcon && $0.siteIconData == Data([1]) } }
            #expect(await queries.calls.isEmpty)

            let nextLoader = ControlledSiteIcons()
            let restored = AppModel(engine: queries, configurationProvider: IconTestConfiguration(),
                                    store: DomainStore(defaults: defaults), iconLoader: nextLoader)
            try await eventually { await nextLoader.calls.count == count }
            let nextCalls = await nextLoader.calls
            #expect(nextCalls.allSatisfy { $0.kind == .cache })
            #expect(Set(nextCalls.map(\.domain)) == Set(DomainStore.defaultDomains))
            for index in nextCalls.indices { await nextLoader.finish(index, data: nil) }
            try await eventually { restored.rows.allSatisfy { !$0.isLoadingIcon } }
            restored.refreshPresentationDate()
            await restored.refreshConfiguration()
            #expect(await nextLoader.calls.count == count)
            #expect(restored.rows.allSatisfy { $0.siteIconData == nil })
            #expect(await queries.calls.isEmpty)
        }
    }

    @Test func savedDomainsOnlyUseCacheAndMissingIconsNeverAutomaticallyRetry() async throws {
        try await withStore { store, _ in
            try store.save([DomainEntry(domain: "example.com"), DomainEntry(domain: "example.org")])
            let loader = ControlledSiteIcons()
            let queries = IconTestQueries()
            let model = AppModel(engine: queries, configurationProvider: IconTestConfiguration(),
                                 store: store, iconLoader: loader)
            try await eventually { await loader.calls.count == 2 }
            #expect(await loader.calls.allSatisfy { $0.kind == .cache })
            await loader.finish(0, data: nil)
            await loader.finish(1, data: nil)
            try await eventually { model.rows.allSatisfy { !$0.isLoadingIcon } }
            model.refreshPresentationDate()
            await model.refreshConfiguration()
            model.queryAll()
            try await eventually { model.rows.allSatisfy { $0.phase == .succeeded } }
            #expect(await loader.calls.count == 2)
            #expect(model.rows.allSatisfy { $0.siteIconData == nil })
            #expect(await queries.calls.count == 2)
            model.refreshSiteIcon(model.rows[0].id)
            try await eventually { await loader.calls.count == 3 }
            #expect(await loader.calls[2].kind == .refresh)
            await loader.fail(2)
            try await eventually { !model.rows[0].isLoadingIcon }
            model.refreshPresentationDate()
            await model.refreshConfiguration()
            #expect(await loader.calls.count == 3)
            #expect(model.rows[0].siteIconData == nil)
        }
    }

    @Test func addingAndRenamingFetchOnceButNormalizedSameNameDoesNotRetry() async throws {
        try await withStore { store, _ in
            try store.save([])
            let loader = ControlledSiteIcons()
            let queries = IconTestQueries()
            let model = AppModel(engine: queries, configurationProvider: IconTestConfiguration(),
                                 store: store, iconLoader: loader)
            #expect(await loader.calls.isEmpty)
            try model.saveDomain(" EXAMPLE.COM. ")
            let id = try #require(model.rows.first?.id)
            try await eventually { await loader.calls.count == 1 }
            #expect(await loader.calls[0] == ControlledSiteIcons.Call(kind: .fetch, domain: "example.com"))
            await loader.finish(0, data: nil)
            try await eventually { !model.rows[0].isLoadingIcon }
            try model.saveDomain("EXAMPLE.COM.", id: id)
            model.refreshPresentationDate()
            await model.refreshConfiguration()
            #expect(await loader.calls.count == 1)
            try model.saveDomain("example.org", id: id)
            try await eventually { await loader.calls.count == 2 }
            #expect(await loader.calls[1] == ControlledSiteIcons.Call(kind: .fetch, domain: "example.org"))
            await loader.finish(1, data: Data([2]))
            try await eventually { model.rows[0].siteIconData == Data([2]) && !model.rows[0].isLoadingIcon }
            try model.saveDomain(" EXAMPLE.ORG ", id: id)
            #expect(await loader.calls.count == 2)
            #expect(model.rows[0].siteIconData == Data([2]))
            #expect(await queries.calls.isEmpty)
        }
    }

    @Test func explicitIconRefreshPreservesSavedDNSResultAndTimestamp() async throws {
        try await withStore { store, defaults in
            try store.save([DomainEntry(domain: "example.com")])
            let loader = ControlledSiteIcons()
            let queries = IconTestQueries()
            let model = AppModel(engine: queries, configurationProvider: IconTestConfiguration(),
                                 store: store, iconLoader: loader)
            let id = try #require(model.rows.first?.id)
            try await eventually { await loader.calls.count == 1 }
            await loader.finish(0, data: Data([1]))
            try await eventually { !model.rows[0].isLoadingIcon }
            await model.refreshConfiguration()
            model.query(id)
            try await eventually { model.rows[0].phase == .succeeded }
            let original = model.rows[0]
            #expect(await loader.calls.count == 1)
            model.refreshSiteIcon(id)
            try await eventually { await loader.calls.count == 2 }
            #expect(await loader.calls[1] == ControlledSiteIcons.Call(kind: .refresh, domain: "example.com"))
            await loader.finish(1, data: Data([2]))
            try await eventually { model.rows[0].siteIconData == Data([2]) && !model.rows[0].isLoadingIcon }
            #expect(model.rows[0].result == original.result)
            #expect(model.rows[0].queriedAt == original.queriedAt)
            #expect(model.rows[0].dnsServers == original.dnsServers)
            #expect(model.rows[0].phase == .succeeded)
            let restored = AppModel(engine: queries, configurationProvider: IconTestConfiguration(),
                                    store: DomainStore(defaults: defaults))
            #expect(restored.rows[0].result == original.result)
            #expect(restored.rows[0].queriedAt == original.queriedAt)
            #expect(await queries.calls.count == 1)
        }
    }

    @Test func lateRepliesFromRenamedOrDeletedRowsCannotReplaceCurrentIcons() async throws {
        try await withStore { store, _ in
            try store.save([])
            let loader = ControlledSiteIcons()
            let model = AppModel(engine: IconTestQueries(), configurationProvider: IconTestConfiguration(),
                                 store: store, iconLoader: loader)
            try model.saveDomain("example.com")
            let firstID = try #require(model.rows.first?.id)
            try await eventually { await loader.calls.count == 1 }
            try model.saveDomain("example.org", id: firstID)
            try await eventually { await loader.calls.count == 2 }
            await loader.finish(1, data: Data([2]))
            try await eventually { model.rows[0].siteIconData == Data([2]) }
            await loader.finish(0, data: Data([99]))
            try await settleReturnedCallback(loader, index: 0)
            #expect(model.rows[0].entry.domain == "example.org")
            #expect(model.rows[0].siteIconData == Data([2]))
            #expect(!model.rows[0].isLoadingIcon)

            model.refreshSiteIcon(firstID)
            try await eventually { await loader.calls.count == 3 }
            model.delete(firstID)
            try model.saveDomain("example.org")
            let nextID = try #require(model.rows.first?.id)
            #expect(nextID != firstID)
            try await eventually { await loader.calls.count == 4 }
            await loader.finish(3, data: Data([3]))
            try await eventually { model.rows[0].siteIconData == Data([3]) }
            await loader.finish(2, data: Data([98]))
            try await settleReturnedCallback(loader, index: 2)
            #expect(model.rows[0].id == nextID)
            #expect(model.rows[0].siteIconData == Data([3]))
            #expect(!model.rows[0].isLoadingIcon)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func cachedReplyCannotOverrideNewFetchOrItsLoadingState(renaming: Bool, cacheFinishesFirst: Bool) async throws {
        try await withStore { store, _ in
            try store.save([DomainEntry(domain: "example.com")])
            let loader = ControlledSiteIcons()
            let model = AppModel(engine: IconTestQueries(), configurationProvider: IconTestConfiguration(),
                                 store: store, iconLoader: loader)
            let id = try #require(model.rows.first?.id)
            try await eventually { await loader.calls.count == 1 }
            #expect(await loader.calls[0].kind == .cache)
            if renaming { try model.saveDomain("example.org", id: id) }
            else { model.refreshSiteIcon(id) }
            try await eventually { await loader.calls.count == 2 }
            #expect(await loader.calls[1].kind == (renaming ? .fetch : .refresh))
            if cacheFinishesFirst {
                await loader.finish(0, data: Data([99]))
                try await settleReturnedCallback(loader, index: 0)
                #expect(model.rows[0].isLoadingIcon)
                #expect(model.rows[0].siteIconData == nil)
                await loader.finish(1, data: Data([2]))
                try await eventually { model.rows[0].siteIconData == Data([2]) && !model.rows[0].isLoadingIcon }
            } else {
                await loader.finish(1, data: Data([2]))
                try await eventually { model.rows[0].siteIconData == Data([2]) && !model.rows[0].isLoadingIcon }
                await loader.finish(0, data: Data([99]))
                try await settleReturnedCallback(loader, index: 0)
                #expect(model.rows[0].siteIconData == Data([2]))
                #expect(!model.rows[0].isLoadingIcon)
            }
        }
    }
}
