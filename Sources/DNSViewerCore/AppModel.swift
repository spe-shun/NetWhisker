import Foundation
import Observation

public enum QueryPhase: Equatable, Sendable {
    case idle, queued, running, succeeded, failed(String), cancelled
    public var label: String {
        switch self {
        case .idle: "未查询"
        case .queued: "等待中"
        case .running: "查询中"
        case .succeeded: "已完成"
        case .failed(let message): message
        case .cancelled: "已取消"
        }
    }
    public var isBusy: Bool { self == .queued || self == .running }
}

public struct DomainRow: Identifiable, Sendable {
    public var entry: DomainEntry
    public var id: UUID { entry.id }
    public var phase: QueryPhase = .idle
    public var result: DomainQueryResult?
    public var queriedAt: Date?
    public var dnsServers: [String] = []
    public var isStale = false
    var generation = UUID()
    public init(entry: DomainEntry) { self.entry = entry }
}

@MainActor @Observable public final class AppModel {
    public private(set) var rows: [DomainRow] = []
    public private(set) var configuration: DNSConfigurationSnapshot?
    public var selectedServiceID = ""
    public private(set) var configurationError: String?
    public private(set) var writeMessage: String?
    public private(set) var isWriting = false
    public var editingError: String?
    public private(set) var isLoadingConfiguration = false
    @ObservationIgnored private let engine: any DomainQuerying
    @ObservationIgnored private let configurationProvider: any DNSConfigurationProviding
    @ObservationIgnored private let store: DomainStore
    @ObservationIgnored private var monitor: NetworkConfigurationMonitor?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var pending: [(id: UUID, token: UUID)] = []
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var configurationGeneration = UUID()
    @ObservationIgnored private let concurrency: Int

    public init(engine: any DomainQuerying = SystemDomainQueryEngine(),
                configurationProvider: any DNSConfigurationProviding = DNSConfigurationController(),
                store: DomainStore = DomainStore(), concurrency: Int = 3) {
        self.engine = engine; self.configurationProvider = configurationProvider
        self.store = store; self.concurrency = max(1, concurrency)
        do { rows = try store.load().map(DomainRow.init) }
        catch { editingError = error.localizedDescription }
    }
    public var isQuerying: Bool { rows.contains { $0.phase.isBusy } }
    public var currentDNSServers: [String] {
        guard let configuration else { return [] }
        return Array(Set(configuration.resolvers.flatMap(\.nameservers))).sorted()
    }
    public func start() {
        guard monitor == nil else { return }
        monitor = NetworkConfigurationMonitor { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleConfigurationRefresh() }
        }
        monitor?.start()
        scheduleConfigurationRefresh()
    }
    private func scheduleConfigurationRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await self?.refreshConfiguration()
        }
    }
    public func refreshConfiguration() async {
        let token = UUID(); configurationGeneration = token
        isLoadingConfiguration = true
        do {
            let snapshot = try await configurationProvider.read()
            guard token == configurationGeneration else { return }
            accept(snapshot); configurationError = nil
        } catch {
            guard token == configurationGeneration else { return }
            configurationError = error.localizedDescription
            configuration = nil
            cancelAll()
            for index in rows.indices where rows[index].result != nil { rows[index].isStale = true }
        }
        isLoadingConfiguration = false
    }
    private func accept(_ snapshot: DNSConfigurationSnapshot) {
        if let previous = configuration, previous.fingerprint != snapshot.fingerprint {
            cancelAll()
            for index in rows.indices where rows[index].result != nil { rows[index].isStale = true }
        }
        configuration = snapshot
        if !snapshot.services.contains(where: { $0.id == selectedServiceID }) {
            selectedServiceID = snapshot.services.first(where: { $0.isEnabled && $0.interfaceName == snapshot.primaryInterface })?.id ?? snapshot.services.first(where: { $0.isEnabled })?.id ?? snapshot.services.first?.id ?? ""
        }
    }
    public func writeDNS(_ action: DNSWriteAction, expectedServiceID: String? = nil) async {
        guard !isWriting else { return }
        if let expectedServiceID,
           expectedServiceID != selectedServiceID || configuration?.services.contains(where: { $0.id == expectedServiceID }) != true {
            writeMessage = "网络服务已变化，请重新打开 DNS 设置。"
            return
        }
        guard let currentConfiguration = configuration, !selectedServiceID.isEmpty else { return }
        guard currentConfiguration.services.contains(where: { $0.id == selectedServiceID }) else {
            writeMessage = "网络服务已变化，请重新打开 DNS 设置。"
            return
        }
        let serviceID = selectedServiceID
        isWriting = true; writeMessage = nil
        let result = await configurationProvider.write(serviceID: serviceID, action: action)
        // Supersede reads started before this transaction's readback.
        configurationGeneration = UUID(); isLoadingConfiguration = false
        if let snapshot = result.snapshot { accept(snapshot); configurationError = nil }
        if result.status == .savedButNotApplied || result.status == .verificationFailed {
            cancelAll()
            for index in rows.indices where rows[index].result != nil { rows[index].isStale = true }
            if result.snapshot == nil { configuration = nil; configurationError = "DNS 可能已改变，但回读失败。请刷新配置。" }
        }
        writeMessage = result.message
        isWriting = false
    }
    public func clearWriteMessage() { writeMessage = nil }
    public func saveDomain(_ value: String, id: UUID? = nil) throws {
        let editingIndex = id.flatMap { target in rows.firstIndex(where: { $0.id == target }) }
        guard id == nil || editingIndex != nil else { throw DomainStoreError.missing }
        let domain = try DomainValidation.normalize(value)
        guard !rows.contains(where: { $0.entry.domain == domain && $0.id != id }) else { throw DomainStoreError.duplicate }
        var entries = rows.map(\.entry)
        if let index = editingIndex {
            entries[index].domain = domain
            try store.save(entries)
            cancel(entries[index].id)
            rows[index] = DomainRow(entry: entries[index])
        } else {
            let entry = DomainEntry(domain: domain)
            entries.append(entry); try store.save(entries)
            rows.append(DomainRow(entry: entry))
        }
        editingError = nil
    }
    public func delete(_ id: UUID) {
        do {
            try store.save(rows.filter { $0.id != id }.map(\.entry))
            cancel(id); rows.removeAll { $0.id == id }
        } catch { editingError = error.localizedDescription }
    }
    public func query(_ id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        cancel(id)
        let token = UUID(); rows[index].generation = token; rows[index].phase = .queued
        rows[index].result = nil; rows[index].queriedAt = nil; rows[index].dnsServers = []; rows[index].isStale = false
        pending.append((id, token)); pump()
    }
    public func queryAll() {
        cancelAll()
        for index in rows.indices {
            let token = UUID(); rows[index].generation = token; rows[index].phase = .queued
            rows[index].result = nil; rows[index].queriedAt = nil; rows[index].dnsServers = []; rows[index].isStale = false
            pending.append((rows[index].id, token))
        }
        pump()
    }
    public func cancel(_ id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let token = rows[index].generation
        pending.removeAll { $0.id == id }
        running[token]?.cancel()
        rows[index].generation = UUID()
        if rows[index].phase.isBusy { rows[index].phase = .cancelled }
    }
    public func cancelAll() {
        pending.removeAll()
        for task in running.values { task.cancel() }
        for index in rows.indices {
            rows[index].generation = UUID()
            if rows[index].phase.isBusy { rows[index].phase = .cancelled }
        }
    }
    private func pump() {
        while running.count < concurrency, !pending.isEmpty {
            let job = pending.removeFirst()
            guard let index = rows.firstIndex(where: { $0.id == job.id && $0.generation == job.token }) else { continue }
            rows[index].phase = .running
            let domain = rows[index].entry.domain
            let servers = currentDNSServers
            let fingerprint = configuration?.fingerprint
            running[job.token] = Task { [weak self, engine] in
                let outcome: Result<DomainQueryResult, Error>
                do { outcome = .success(try await engine.query(domain: domain)) }
                catch { outcome = .failure(error) }
                guard let self else { return }
                self.running.removeValue(forKey: job.token)
                if let index = self.rows.firstIndex(where: { $0.id == job.id && $0.generation == job.token }) {
                    switch outcome {
                    case .success(let result):
                        self.rows[index].result = result; self.rows[index].phase = .succeeded
                        self.rows[index].queriedAt = Date(); self.rows[index].dnsServers = servers
                        self.rows[index].isStale = fingerprint != self.configuration?.fingerprint
                    case .failure(let error):
                        self.rows[index].phase = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
                    }
                }
                self.pump()
            }
        }
    }
}
