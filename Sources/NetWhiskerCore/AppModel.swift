import Foundation
import Observation

public enum QueryPhase: Equatable, Sendable, Codable {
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
    public var siteIconData: Data?
    public var isLoadingIcon = false
    var siteIconGeneration = UUID()
    var resultConfigurationFingerprint: String?
    var generation = UUID()
    public init(entry: DomainEntry) { self.entry = entry }
}

@MainActor @Observable public final class AppModel {
    public var dnsEnabled: Bool {
        get { moduleEnabled }
        set {
            guard newValue != moduleEnabled, !isWriting else { return }
            moduleEnabled = newValue
            moduleDefaults?.set(newValue, forKey: Self.moduleKey)
            if newValue {
                if hasStarted { startMonitoring() }
                for row in rows { loadSiteIcon(row.id, operation: .cached) }
            } else {
                stopMonitoring()
            }
        }
    }
    private var moduleEnabled: Bool
    private static let moduleKey = "dnsModule.enabled"
    @ObservationIgnored private let moduleDefaults: UserDefaults?
    @ObservationIgnored private var hasStarted = false

    public private(set) var rows: [DomainRow] = []
    public private(set) var configuration: DNSConfigurationSnapshot?
    public var selectedServiceID = ""
    public private(set) var configurationError: String?
    public private(set) var writeMessage: String?
    public private(set) var isWriting = false
    public var editingError: String?
    public private(set) var isLoadingConfiguration = false
    public private(set) var queryStorageError: String?
    /// Refreshed by user interaction or a completed query, never by a timer.
    public private(set) var presentationDate = Date()
    @ObservationIgnored private let engine: any DomainQuerying
    @ObservationIgnored private let configurationProvider: any DNSConfigurationProviding
    @ObservationIgnored private let store: DomainStore
    @ObservationIgnored private let iconLoader: (any SiteIconLoading)?
    @ObservationIgnored private var iconTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var monitor: NetworkConfigurationMonitor?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var pending: [(id: UUID, token: UUID)] = []
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var configurationGeneration = UUID()
    public static let dnsTimeoutOptions = [3, 5, 7, 10, 15, 30]
    public static let dnsConcurrencyOptions = Array(1...6)
    private static let timeoutKey = "dnsModule.resolutionTimeoutSeconds"
    private static let concurrencyKey = "dnsModule.concurrentDomains"
    private var timeoutSeconds: Int
    private var concurrency: Int

    public var dnsTimeoutSeconds: Int {
        get { timeoutSeconds }
        set {
            guard Self.dnsTimeoutOptions.contains(newValue), newValue != timeoutSeconds else { return }
            timeoutSeconds = newValue
            moduleDefaults?.set(newValue, forKey: Self.timeoutKey)
        }
    }

    public var dnsConcurrency: Int {
        get { concurrency }
        set {
            guard Self.dnsConcurrencyOptions.contains(newValue), newValue != concurrency else { return }
            concurrency = newValue
            moduleDefaults?.set(newValue, forKey: Self.concurrencyKey)
            pump()
        }
    }

    @ObservationIgnored private var savedQueries: [UUID: SavedDomainQuery] = [:]

    public init(engine: any DomainQuerying = SystemDomainQueryEngine(),
                configurationProvider: any DNSConfigurationProviding = DNSConfigurationController(),
                store: DomainStore = DomainStore(), concurrency: Int = 3,
                iconLoader: (any SiteIconLoading)? = nil, moduleDefaults: UserDefaults? = nil) {
        self.moduleDefaults = moduleDefaults
        moduleEnabled = moduleDefaults?.object(forKey: Self.moduleKey) as? Bool ?? true
        self.engine = engine; self.configurationProvider = configurationProvider
        self.store = store
        let savedTimeout = moduleDefaults?.integer(forKey: Self.timeoutKey) ?? 0
        let savedConcurrency = moduleDefaults?.integer(forKey: Self.concurrencyKey) ?? 0
        timeoutSeconds = Self.dnsTimeoutOptions.contains(savedTimeout) ? savedTimeout : 7
        self.concurrency = Self.dnsConcurrencyOptions.contains(savedConcurrency) ? savedConcurrency : max(1, concurrency)
        self.iconLoader = iconLoader
        do { rows = try store.load().map(DomainRow.init) }
        catch { editingError = error.localizedDescription; return }
        do {
            let records = try store.loadQueries()
            for record in records {
                guard let index = rows.firstIndex(where: { $0.entry == record.entry }) else { continue }
                savedQueries[record.entry.id] = record
                rows[index].phase = record.phase
                rows[index].result = record.result
                rows[index].queriedAt = record.queriedAt
                rows[index].dnsServers = record.dnsServers
                rows[index].isStale = record.isStale
                rows[index].resultConfigurationFingerprint = record.configurationFingerprint
            }
        } catch { queryStorageError = error.localizedDescription }
        if moduleEnabled {
            for row in rows { loadSiteIcon(row.id, operation: .cached) }
        }
    }
    private enum IconOperation { case cached, acquire, refresh }
    public func refreshSiteIcon(_ id: UUID) { loadSiteIcon(id, operation: .refresh) }
    private func loadSiteIcon(_ id: UUID, operation: IconOperation) {
        guard dnsEnabled, let iconLoader, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        iconTasks.removeValue(forKey: id)?.cancel()
        let token = UUID()
        let domain = rows[index].entry.domain
        rows[index].siteIconGeneration = token
        rows[index].isLoadingIcon = operation != .cached
        iconTasks[id] = Task { [weak self] in
            let data: Data?
            do {
                switch operation {
                case .cached: data = await iconLoader.cachedIcon(for: domain)
                case .acquire: data = try await iconLoader.icon(for: domain)
                case .refresh: data = try await iconLoader.refreshIcon(for: domain)
                }
            } catch { data = nil }
            guard !Task.isCancelled, let self,
                  let index = self.rows.firstIndex(where: { $0.id == id && $0.entry.domain == domain && $0.siteIconGeneration == token }) else { return }
            self.rows[index].siteIconData = data
            self.rows[index].isLoadingIcon = false
            self.iconTasks[id] = nil
        }
    }
    public func refreshPresentationDate() { presentationDate = Date() }
    public var isQuerying: Bool { rows.contains { $0.phase.isBusy } }
    public var currentDNSServers: [String] {
        guard let configuration else { return [] }
        return Array(Set(configuration.resolvers.flatMap(\.nameservers))).sorted()
    }
    public func start() {
        hasStarted = true
        if dnsEnabled { startMonitoring() }
    }
    private func stopMonitoring() {
        monitor?.stop()
        monitor = nil
        refreshTask?.cancel()
        refreshTask = nil
        configurationGeneration = UUID()
        isLoadingConfiguration = false
        cancelAll()
        for task in iconTasks.values { task.cancel() }
        iconTasks.removeAll()
        for i in rows.indices { rows[i].isLoadingIcon = false }
        configuration = nil
        configurationError = nil
        writeMessage = nil
    }
    private func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NetworkConfigurationMonitor { [weak self] in
            Task { @MainActor [weak self] in self?.scheduleConfigurationRefresh() }
        }
        monitor?.start()
        scheduleConfigurationRefresh()
    }
    private func scheduleConfigurationRefresh() {
        guard dnsEnabled else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await self?.refreshConfiguration()
        }
    }
    public func refreshConfiguration() async {
        guard dnsEnabled else { return }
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
            persistQueriesIfPresent()
        }
        isLoadingConfiguration = false
    }
    private func accept(_ snapshot: DNSConfigurationSnapshot) {
        let fingerprint = snapshot.fingerprint
        if let previous = configuration, previous.fingerprint != fingerprint {
            cancelAll()
            for index in rows.indices where rows[index].result != nil { rows[index].isStale = true }
        }
        // Also compare restored results with the first configuration read after launch.
        var changed = false
        for index in rows.indices where rows[index].result != nil && !rows[index].isStale {
            if rows[index].resultConfigurationFingerprint != fingerprint {
                rows[index].isStale = true
                changed = true
            }
        }
        if changed || configuration?.fingerprint != fingerprint { persistQueriesIfPresent() }
        configuration = snapshot
        if !snapshot.services.contains(where: { $0.id == selectedServiceID }) {
            selectedServiceID = snapshot.primaryService?.id ?? snapshot.services.first(where: { $0.isEnabled })?.id ?? snapshot.services.first?.id ?? ""
        }
    }
    public func writeDNS(_ action: DNSWriteAction, expectedServiceID: String? = nil) async {
        guard dnsEnabled, !isWriting else { return }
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
        await applyDNS {
            await configurationProvider.write(serviceID: serviceID, action: action)
        }
    }

    public func writePrimaryDNS(_ action: DNSWriteAction, expectedServiceID: String) async {
        guard dnsEnabled, !isWriting else { return }
        guard configuration?.primaryService?.id == expectedServiceID else {
            writeMessage = DNSConfigurationError.primaryChanged.localizedDescription
            return
        }
        await applyDNS(missingReadbackMessage: "无法确认当前主网络的 DNS 配置。请刷新配置。") {
            await configurationProvider.writePrimary(serviceID: expectedServiceID, action: action)
        }
    }

    public func writeCurrentAdapterDNS(_ action: DNSWriteAction, expectedServiceID: String) async {
        guard dnsEnabled, !isWriting else { return }
        guard configuration?.currentAdapterService?.id == expectedServiceID else {
            writeMessage = "当前网卡已变化，请重新选择 DNS 预设。"
            return
        }
        await applyDNS(missingReadbackMessage: "无法确认当前网卡的 DNS 配置。请刷新配置。") {
            await configurationProvider.writeCurrentAdapter(serviceID: expectedServiceID, action: action)
        }
    }

    public func writeSystemDNS(_ action: DNSWriteAction, expectedServiceIDs: [String]) async {
        guard dnsEnabled, !isWriting else { return }
        guard let configuration, !expectedServiceIDs.isEmpty,
              configuration.systemServices.map(\.id).sorted() == expectedServiceIDs.sorted() else {
            writeMessage = "系统 DNS 的目标服务已变化，请重新选择 DNS 预设。"
            return
        }
        await applyDNS {
            await configurationProvider.writeSystem(serviceIDs: expectedServiceIDs, action: action)
        }
    }

    private func applyDNS(missingReadbackMessage: String? = nil, write: () async -> DNSWriteResult) async {
        isWriting = true
        writeMessage = nil
        let result = await write()
        // Supersede reads started before this transaction's readback.
        configurationGeneration = UUID(); isLoadingConfiguration = false
        if let snapshot = result.snapshot { accept(snapshot); configurationError = nil }
        if result.status == .savedButNotApplied || result.status == .verificationFailed
            || (missingReadbackMessage != nil && result.snapshot == nil) {
            cancelAll()
            for index in rows.indices where rows[index].result != nil { rows[index].isStale = true }
            persistQueriesIfPresent()
            if result.snapshot == nil {
                configuration = nil
                configurationError = missingReadbackMessage ?? "DNS 可能已改变，但回读失败。请刷新配置。"
            }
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
            guard entries[index].domain != domain else { editingError = nil; return }
            entries[index].domain = domain
            try store.save(entries)
            cancel(entries[index].id)
            rows[index] = DomainRow(entry: entries[index])
            persistQueries()
            loadSiteIcon(entries[index].id, operation: .acquire)
        } else {
            let entry = DomainEntry(domain: domain)
            entries.append(entry); try store.save(entries)
            rows.append(DomainRow(entry: entry))
            loadSiteIcon(entry.id, operation: .acquire)
        }
        editingError = nil
    }
    public func delete(_ id: UUID) {
        do {
            try store.save(rows.filter { $0.id != id }.map(\.entry))
            iconTasks.removeValue(forKey: id)?.cancel()
            cancel(id); rows.removeAll { $0.id == id }
            persistQueries()
        } catch { editingError = error.localizedDescription }
    }
    public func query(_ id: UUID) {
        guard dnsEnabled else { return }
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        cancel(id)
        let token = UUID(); rows[index].generation = token; rows[index].phase = .queued
        pending.append((id, token)); pump()
    }
    public func queryAll() {
        guard dnsEnabled else { return }
        cancelAll()
        for index in rows.indices {
            let token = UUID(); rows[index].generation = token; rows[index].phase = .queued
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
        if rows[index].phase.isBusy { rows[index].phase = .cancelled; persistQueries() }
    }
    public func cancelAll() {
        pending.removeAll()
        for task in running.values { task.cancel() }
        var changed = false
        for index in rows.indices {
            rows[index].generation = UUID()
            if rows[index].phase.isBusy { rows[index].phase = .cancelled; changed = true }
        }
        if changed { persistQueries() }
    }
    private func persistQueriesIfPresent() {
        // A configuration refresh must not replace an unreadable history with an empty file.
        if rows.contains(where: { $0.result != nil }) { persistQueries() }
    }
    private func persistQueries() {
        let entries = Set(rows.map(\.id))
        savedQueries = savedQueries.filter { entries.contains($0.key) }
        for row in rows where !row.phase.isBusy {
            if row.phase == .idle { savedQueries.removeValue(forKey: row.id); continue }
            savedQueries[row.id] = SavedDomainQuery(entry: row.entry, phase: row.phase,
                result: row.result, queriedAt: row.queriedAt, dnsServers: row.dnsServers,
                configurationFingerprint: row.resultConfigurationFingerprint, isStale: row.isStale)
        }
        do {
            // Keep the previous terminal record of each in-flight row until it finishes.
            try store.saveQueries(rows.compactMap { savedQueries[$0.id] })
            queryStorageError = nil
        } catch { queryStorageError = error.localizedDescription }
    }
    private func pump() {
        while running.count < concurrency, !pending.isEmpty {
            let job = pending.removeFirst()
            guard let index = rows.firstIndex(where: { $0.id == job.id && $0.generation == job.token }) else { continue }
            rows[index].phase = .running
            let domain = rows[index].entry.domain
            let servers = currentDNSServers
            let fingerprint = configuration?.fingerprint
            let timeout = TimeInterval(dnsTimeoutSeconds)
            running[job.token] = Task { [weak self, engine] in
                let outcome: Result<DomainQueryResult, Error>
                do { outcome = .success(try await engine.query(domain: domain, dnsTimeout: timeout)) }
                catch { outcome = .failure(error) }
                guard let self else { return }
                self.running.removeValue(forKey: job.token)
                if let index = self.rows.firstIndex(where: { $0.id == job.id && $0.generation == job.token }) {
                    switch outcome {
                    case .success(let result):
                        self.rows[index].result = result; self.rows[index].phase = .succeeded
                        self.rows[index].queriedAt = Date(); self.rows[index].dnsServers = servers
                        self.rows[index].isStale = fingerprint != self.configuration?.fingerprint
                        self.rows[index].resultConfigurationFingerprint = fingerprint
                    case .failure(let error):
                        self.rows[index].phase = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
                    }
                    self.refreshPresentationDate()
                    self.persistQueries()
                }
                self.pump()
            }
        }
    }
}
