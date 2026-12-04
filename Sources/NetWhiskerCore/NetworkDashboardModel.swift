import Foundation
import Network
import Observation

public enum NetworkMenuStatus: String, CaseIterable, Sendable {
    case active, pending, failed, offline, paused
}

public enum TrafficSamplingMode: String, CaseIterable, Sendable {
    case off, whileVisible, always
}

public struct NetworkTrafficRate: Equatable, Sendable {
    public let interfaceName: String
    public let downloadBytesPerSecond: Double
    public let uploadBytesPerSecond: Double
    public let sampledAt: Date
}

@MainActor @Observable
public final class NetworkDashboardModel {
    public static let trafficHistoryDuration: TimeInterval = 600
    public static let menuTrafficHistoryDuration: TimeInterval = 60
    private static let maximumTrafficGap: TimeInterval = 15

    public private(set) var menuStatus: NetworkMenuStatus = .pending
    public let environmentInspector: NetworkEnvironmentInspector
    public private(set) var environment: NetworkEnvironmentSnapshot?
    public private(set) var menuConnectionDetails: MenuConnectionDetails?
    public private(set) var isLoadingMenuConnection = false
    public private(set) var traffic: NetworkTrafficRate?
    public private(set) var widgetTraffic: NetworkTrafficRate?
    public private(set) var trafficHistory: [NetworkTrafficRate] = []
    public var menuTrafficHistory: [NetworkTrafficRate] {
        guard let latest = trafficHistory.last else { return [] }
        let cutoff = latest.sampledAt.addingTimeInterval(-Self.menuTrafficHistoryDuration)
        guard let expired = trafficHistory.lastIndex(where: { $0.sampledAt < cutoff }) else { return trafficHistory }
        return Array(trafficHistory[trafficHistory.index(after: expired)...])
    }
    public private(set) var qualityTargets: [NetworkQualityTarget]
    public var qualityTarget: String { qualityTargets.first?.url.absoluteString ?? "" }
    public var failedQualityTargets: [NetworkQualityTarget] { qualityTargets.filter(\.failedOnCurrentPath) }
    public private(set) var quality: NetworkQualitySummary = .empty
    public private(set) var qualityConfigurationRevision = 0

    public var environmentEnabled: Bool {
        didSet {
            guard oldValue != environmentEnabled else { return }
            defaults.set(environmentEnabled, forKey: Keys.environment)
            if watching && wantsPath { refreshPath() } else { configure() }
        }
    }

    public var trafficMode: TrafficSamplingMode {
        didSet {
            guard oldValue != trafficMode else { return }
            defaults.set(trafficMode.rawValue, forKey: Keys.traffic)
            configure()
        }
    }

    public var qualityEnabled: Bool {
        get { probeEnabled }
        set {
            let enabled = newValue && !qualityTargets.isEmpty
            guard probeEnabled != enabled else { return }
            probeEnabled = enabled
            defaults.set(enabled, forKey: Keys.quality)
            if !enabled { cancelProbes() }
            configure()
        }
    }

    public static let qualityIntervalOptions = [15, 30, 60, 300, 900]
    public static let qualityTimeoutOptions = [3, 5, 8, 15, 30]
    public static let qualityConcurrencyOptions = [1, 2, 4]

    public var qualityIntervalSeconds: Int {
        didSet {
            guard Self.qualityIntervalOptions.contains(qualityIntervalSeconds) else { qualityIntervalSeconds = oldValue; return }
            guard qualityIntervalSeconds != oldValue else { return }
            defaults.set(qualityIntervalSeconds, forKey: Keys.interval)
            if nextRound != nil {
                nextRound = now().addingTimeInterval(Double(qualityIntervalSeconds))
                scheduleQualityWake()
            }
        }
    }
    public var qualityTimeoutSeconds: Int {
        didSet {
            guard Self.qualityTimeoutOptions.contains(qualityTimeoutSeconds) else { qualityTimeoutSeconds = oldValue; return }
            if qualityTimeoutSeconds != oldValue { defaults.set(qualityTimeoutSeconds, forKey: Keys.timeout) }
        }
    }
    public var qualityConcurrency: Int {
        didSet {
            guard Self.qualityConcurrencyOptions.contains(qualityConcurrency) else { qualityConcurrency = oldValue; return }
            if qualityConcurrency != oldValue {
                defaults.set(qualityConcurrency, forKey: Keys.concurrency)
                dispatchProbes()
            }
        }
    }

    private var probeEnabled: Bool
    private enum Keys {
        static let environment = "networkDashboard.environmentEnabled"
        static let traffic = "networkDashboard.trafficMode"
        static let quality = "networkDashboard.qualityEnabled"
        static let interval = "networkDashboard.qualityIntervalSeconds"
        static let timeout = "networkDashboard.qualityTimeoutSeconds"
        static let concurrency = "networkDashboard.qualityConcurrency"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let readPath: (Bool) -> DashboardNetworkPath
    @ObservationIgnored private let readCounters: (String) -> TrafficCounters?
    @ObservationIgnored private let request: @Sendable (URL, Int) async throws -> Bool
    @ObservationIgnored private let makeObserver: (@escaping @Sendable () -> Void) -> (any DashboardNetworkObserving)?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let readMenuConnection: @Sendable (MenuConnectionTarget, NWInterface.InterfaceType?, Bool) async -> MenuConnectionDetails
    @ObservationIgnored private var started = false
    @ObservationIgnored private var managementWindowVisible = false
    @ObservationIgnored private var menuPanelVisible = false
    @ObservationIgnored private var environmentPageOpen = false
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var path: DashboardNetworkPath?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var observer: (any DashboardNetworkObserving)?
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var menuConnectionTask: Task<Void, Never>?
    @ObservationIgnored private var menuConnectionTarget: MenuConnectionTarget?
    @ObservationIgnored private var trafficTask: Task<Void, Never>?
    @ObservationIgnored private var qualityTask: Task<Void, Never>?
    @ObservationIgnored private var widgetPathIdentity: [String]?
    @ObservationIgnored private var previousCounters: TrafficCounters?
    @ObservationIgnored private var activeInterval: Int?
    @ObservationIgnored private var windows: [UUID: QualityWindow] = [:]
    @ObservationIgnored private var pending: [UUID] = []
    @ObservationIgnored private var running: [UUID: (target: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var nextRound: Date?
    @ObservationIgnored private var nextWake: Date?
    @ObservationIgnored private var lastPathStatus: NWPath.Status?

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, readPath: SystemNetworkDashboard.readPath,
                  readCounters: InterfaceTrafficReader().counters, request: HTTPQualityProbe.check,
                  makeObserver: { NetworkConfigurationMonitor(onChange: $0) }, now: Date.init)
    }

    init(defaults: UserDefaults, readPath: @escaping (Bool) -> DashboardNetworkPath,
         readCounters: @escaping (String) -> TrafficCounters?, request: @escaping @Sendable (URL, Int) async throws -> Bool,
         makeObserver: @escaping (@escaping @Sendable () -> Void) -> (any DashboardNetworkObserving)?, now: @escaping () -> Date,
         environmentInspector: NetworkEnvironmentInspector = NetworkEnvironmentInspector(),
         readMenuConnection: @escaping @Sendable (MenuConnectionTarget, NWInterface.InterfaceType?, Bool) async -> MenuConnectionDetails = {
             await MenuConnectionDetails.read(interface: $0.interfaceName, serviceName: $0.serviceName, hardware: $0.hardware,
                                              interfaceType: $1, isExpensive: $2)
         }) {
        self.environmentInspector = environmentInspector
        self.readMenuConnection = readMenuConnection
        self.defaults = defaults
        self.readPath = readPath
        self.readCounters = readCounters
        self.request = request
        self.makeObserver = makeObserver
        self.now = now
        environmentEnabled = defaults.object(forKey: Keys.environment) as? Bool ?? true
        trafficMode = TrafficSamplingMode(rawValue: defaults.string(forKey: Keys.traffic) ?? "") ?? .always
        let targets = QualityTargetPreferences.load(from: defaults)
        qualityTargets = targets
        let wasEnabled = defaults.bool(forKey: Keys.quality)
        probeEnabled = wasEnabled && !targets.isEmpty
        if wasEnabled && targets.isEmpty { defaults.set(false, forKey: Keys.quality) }
        func setting(_ key: String, options: [Int], fallback: Int) -> Int {
            let value = defaults.integer(forKey: key)
            return options.contains(value) ? value : fallback
        }
        qualityIntervalSeconds = setting(Keys.interval, options: Self.qualityIntervalOptions, fallback: 60)
        qualityTimeoutSeconds = setting(Keys.timeout, options: Self.qualityTimeoutOptions, fallback: 8)
        qualityConcurrency = setting(Keys.concurrency, options: Self.qualityConcurrencyOptions, fallback: 2)
    }

    deinit {
        observer?.stop()
        updateTask?.cancel()
        menuConnectionTask?.cancel()
        trafficTask?.cancel()
        qualityTask?.cancel()
        for probe in running.values { probe.task.cancel() }
    }

    public func start() {
        guard !started else { return }
        started = true
        configure()
    }

    public func stop() {
        guard started else { return }
        started = false
        configure()
    }

    public func setWindowVisible(_ visible: Bool, managementVisible: Bool = false, menuVisible: Bool = false) {
        if managementWindowVisible != managementVisible {
            managementWindowVisible = managementVisible
            updateEnvironmentInspector()
        }
        if menuPanelVisible != menuVisible {
            menuPanelVisible = menuVisible
            updateMenuConnection()
        }
        guard self.visible != visible else { return }
        self.visible = visible
        configure()
    }

    public func setEnvironmentPageOpen(_ open: Bool) {
        environmentPageOpen = open
        updateEnvironmentInspector()
    }

    public func refreshEnvironment() {
        guard environmentDetailsVisible else { return }
        refreshPath()
    }

    private var environmentDetailsVisible: Bool {
        started && !sleeping && environmentEnabled && environmentPageOpen && managementWindowVisible
    }

    private func updateEnvironmentInspector(changed: Bool = false) {
        let visible = environmentDetailsVisible
        environmentInspector.update(visible: visible, changed: changed,
                                   path: visible ? observer?.currentPath?.environmentGroup : nil)
    }

    private func updateMenuConnection(refresh: Bool = false, clear: Bool = false) {
        guard started, !sleeping, environmentEnabled, menuPanelVisible, let target = path?.menuConnection else {
            guard menuConnectionTarget != nil else { return }
            menuConnectionTask?.cancel()
            menuConnectionTask = nil
            menuConnectionTarget = nil
            menuConnectionDetails = nil
            isLoadingMenuConnection = false
            return
        }
        let changed = menuConnectionTarget != target
        guard refresh || changed else { return }
        menuConnectionTask?.cancel()
        if clear || changed { menuConnectionDetails = nil }
        menuConnectionTarget = target
        isLoadingMenuConnection = true

        let networkPath = observer?.currentPath
        let type = networkPath?.availableInterfaces.first(where: { $0.name == target.interfaceName })?.type
        let onPath = path?.environment.interfaceName == target.interfaceName
            || type.map { networkPath?.usesInterfaceType($0) == true } == true
        let isExpensive = onPath && networkPath?.isExpensive == true
        menuConnectionTask = Task { [weak self, readMenuConnection] in
            guard !Task.isCancelled else { return }
            let details = await readMenuConnection(target, type, isExpensive)
            guard let self, !Task.isCancelled else { return }
            if menuConnectionDetails != details { menuConnectionDetails = details }
            isLoadingMenuConnection = false
            menuConnectionTask = nil
        }
    }

    public func setSleeping(_ sleeping: Bool) {
        guard self.sleeping != sleeping else { return }
        self.sleeping = sleeping
        configure()
    }

    @discardableResult
    public func setQualityTarget(_ text: String) -> Bool {
        do {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let first = qualityTargets.first { removeQualityTarget(first.id) }
            } else if let first = qualityTargets.first {
                try updateQualityTarget(first.id, to: text)
            } else {
                try addQualityTarget(text)
            }
            return true
        } catch { return false }
    }

    @discardableResult
    public func addQualityTarget(_ text: String) throws -> UUID {
        let url = try validatedURL(text)
        let target = NetworkQualityTarget(id: UUID(), url: url)
        qualityTargets.append(target)
        qualityConfigurationRevision &+= 1
        QualityTargetPreferences.save(qualityTargets, to: defaults)
        if qualityEnabled { checkQualityTarget(target.id) }
        return target.id
    }

    public func updateQualityTarget(_ id: UUID, to text: String) throws {
        guard let index = qualityTargets.firstIndex(where: { $0.id == id }) else { throw NetworkQualityTargetError.missingTarget }
        let url = try validatedURL(text, excluding: id)
        guard qualityTargets[index].url != url else { return }
        cancelTarget(id)
        windows[id] = nil
        qualityTargets[index] = NetworkQualityTarget(id: id, url: url)
        refreshQualitySummary()
        qualityConfigurationRevision &+= 1
        QualityTargetPreferences.save(qualityTargets, to: defaults)
        if qualityEnabled { checkQualityTarget(id) }
        configure()
    }

    public func removeQualityTarget(_ id: UUID) {
        guard let index = qualityTargets.firstIndex(where: { $0.id == id }) else { return }
        cancelTarget(id)
        windows[id] = nil
        qualityTargets.remove(at: index)
        refreshQualitySummary()
        qualityConfigurationRevision &+= 1
        QualityTargetPreferences.save(qualityTargets, to: defaults)
        if qualityTargets.isEmpty { qualityEnabled = false }
        configure()
    }

    private func validatedURL(_ text: String, excluding id: UUID? = nil) throws -> URL {
        guard let url = QualityTargetPreferences.canonicalURL(text, allowsBareDomain: true) else { throw NetworkQualityTargetError.invalidURL }
        guard !qualityTargets.contains(where: { $0.url == url && $0.id != id }) else { throw NetworkQualityTargetError.duplicateURL }
        return url
    }

    public func checkQualityTarget(_ id: UUID) { enqueueChecks([id]) }
    public func checkAllQualityTargets() { enqueueChecks(qualityTargets.map(\.id)) }

    private var wantsTraffic: Bool { trafficMode == .always || (visible && trafficMode == .whileVisible) }
    private var keepWidgetSample: Bool { started && !sleeping && !visible && trafficMode == .whileVisible }
    private var wantsPath: Bool { started && !sleeping && (environmentEnabled || wantsTraffic || probeEnabled || qualityTargets.contains(where: \.isChecking)) }

    private func updateMenuStatus() {
        let next: NetworkMenuStatus
        if !started { next = .pending }
        else if !wantsPath { next = .paused }
        else {
            switch lastPathStatus {
            case .satisfied: next = probeEnabled && qualityTargets.contains(where: \.failedOnCurrentPath) ? .failed : .active
            case .unsatisfied: next = .offline
            default: next = .pending
            }
        }
        if menuStatus != next { menuStatus = next }
    }

    private func configure() {
        guard wantsPath else {
            updateEnvironmentInspector()
            updateMenuConnection()
            watching = false
            lastPathStatus = nil
            observer?.stop()
            observer = nil
            updateTask?.cancel()
            updateTask = nil
            stopTraffic(keepWidget: keepWidgetSample)
            cancelProbes()
            scheduleQualityWake()
            if environment != nil { environment = nil }
            if !sleeping { path = nil }
            updateMenuStatus()
            return
        }
        if !watching {
            watching = true
            observer = makeObserver { [weak self] in Task { @MainActor in self?.schedulePathRead() } }
            observer?.start()
            refreshPath()
        } else {
            updateEnvironmentInspector()
            updateMenuConnection()
            updateServices()
        }
    }

    private func schedulePathRead() {
        guard wantsPath, updateTask == nil else { return }
        updateTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150), tolerance: .milliseconds(60)) } catch { return }
            self?.updateTask = nil
            self?.refreshPath()
        }
    }

    func refreshPath() {
        guard wantsPath else { return }
        let next = readPath(environmentEnabled)
        let status = observer?.lastPathStatus
        let didChangeStatus = lastPathStatus != nil && lastPathStatus != status
        lastPathStatus = status
        if let widgetPathIdentity, widgetPathIdentity != next.identity || widgetTraffic?.interfaceName != next.trafficInterface {
            clearWidgetTraffic()
        }
        if let path, didChangeStatus || path.identity != next.identity || path.trafficInterface != next.trafficInterface {
            stopTraffic()
            cancelProbes()
        }
        let changedConnection = path?.identity != next.identity
        path = next
        updateEnvironmentInspector(changed: true)
        updateMenuConnection(refresh: true, clear: changedConnection)
        updateServices()
    }

    private func updateServices() {
        let display = environmentEnabled ? path?.environment : nil
        if display != environment { environment = display }
        if wantsTraffic, let interface = path?.trafficInterface {
            startTraffic(interface: interface, interval: visible ? 2 : 5)
        } else {
            stopTraffic(keepWidget: keepWidgetSample)
        }
        if probeEnabled, nextRound == nil {
            nextRound = now().addingTimeInterval(Double(qualityIntervalSeconds))
            checkAllQualityTargets()
        }
        expireQualitySamples()
        scheduleQualityWake()
        updateMenuStatus()
    }

    private func clearWidgetTraffic() {
        if widgetTraffic != nil { widgetTraffic = nil }
        widgetPathIdentity = nil
    }

    private func stopTraffic(keepWidget: Bool = false) {
        if !keepWidget { clearWidgetTraffic() }
        trafficTask?.cancel()
        trafficTask = nil
        activeInterval = nil
        previousCounters = nil
        if traffic != nil { traffic = nil }
        if !trafficHistory.isEmpty { trafficHistory = [] }
    }

    private func startTraffic(interface: String, interval: Int) {
        guard trafficTask == nil || activeInterval != interval else { return }
        trafficTask?.cancel()
        if previousCounters == nil { previousCounters = readCounters(interface) }
        activeInterval = interval
        trafficTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval), tolerance: .milliseconds(300)) } catch { return }
                guard let self else { return }
                self.sampleTraffic(interface: interface)
            }
        }
    }

    func sampleTraffic(interface: String) {
        guard wantsPath, wantsTraffic, interface == path?.trafficInterface else { return }
        let current = readCounters(interface)
        defer { previousCounters = current }
        guard let current, let previous = previousCounters, current.interfaceIndex == previous.interfaceIndex,
              current.received >= previous.received, current.sent >= previous.sent,
              current.uptime > previous.uptime, current.uptime - previous.uptime <= Self.maximumTrafficGap else {
            traffic = nil
            clearWidgetTraffic()
            trafficHistory = []
            return
        }
        let elapsed = current.uptime - previous.uptime
        let rate = NetworkTrafficRate(interfaceName: interface,
                                      downloadBytesPerSecond: Double(current.received - previous.received) / elapsed,
                                      uploadBytesPerSecond: Double(current.sent - previous.sent) / elapsed, sampledAt: now())
        traffic = rate
        widgetTraffic = rate
        widgetPathIdentity = path?.identity
        appendTrafficSample(rate)
    }

    private func appendTrafficSample(_ rate: NetworkTrafficRate) {
        if let latest = trafficHistory.last {
            let wallTimeElapsed = rate.sampledAt.timeIntervalSince(latest.sampledAt)
            if wallTimeElapsed <= 0 || wallTimeElapsed > Self.maximumTrafficGap {
                trafficHistory = []
            }
        }
        let cutoff = rate.sampledAt.addingTimeInterval(-Self.trafficHistoryDuration)
        let expired = trafficHistory.prefix { $0.sampledAt < cutoff }.count
        if expired > 0 { trafficHistory.removeFirst(expired) }
        trafficHistory.append(rate)
    }

    private func cancelTarget(_ id: UUID) {
        pending.removeAll { $0 == id }
        for probe in running.values where probe.target == id { probe.task.cancel() }
    }

    private func cancelProbes() {
        nextRound = nil
        pending.removeAll()
        for probe in running.values { probe.task.cancel() }
        for i in qualityTargets.indices where qualityTargets[i].isChecking || qualityTargets[i].failedOnCurrentPath {
            qualityTargets[i].isChecking = false
            qualityTargets[i].failedOnCurrentPath = false
        }
    }

    private func enqueueChecks(_ ids: [UUID]) {
        guard started, !sleeping else { return }
        let requested = Set(ids)
        for index in qualityTargets.indices where requested.contains(qualityTargets[index].id) && !qualityTargets[index].isChecking {
            qualityTargets[index].isChecking = true
            pending.append(qualityTargets[index].id)
        }
        if !watching && !pending.isEmpty { configure() }
        dispatchProbes()
    }

    private func dispatchProbes() {
        while running.count < qualityConcurrency, !pending.isEmpty {
            let id = pending.removeFirst()
            guard let target = qualityTargets.first(where: { $0.id == id }) else { continue }
            let runID = UUID()
            let request = self.request
            let timeout = qualityTimeoutSeconds
            let task = Task { [weak self] in
                let clock = ContinuousClock()
                let start = clock.now
                let succeeded: Bool?
                do {
                    try Task.checkCancellation()
                    succeeded = try await request(target.url, timeout)
                } catch is CancellationError { succeeded = nil }
                catch let error as URLError where error.code == .cancelled { succeeded = nil }
                catch { succeeded = false }
                let elapsed = start.duration(to: clock.now).components
                let milliseconds = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                self?.finishProbe(runID, succeeded: succeeded, milliseconds: milliseconds)
            }
            running[runID] = (id, task)
        }
    }

    private func finishProbe(_ runID: UUID, succeeded: Bool?, milliseconds: Double) {
        guard let probe = running.removeValue(forKey: runID) else { return }
        if !probe.task.isCancelled, let index = qualityTargets.firstIndex(where: { $0.id == probe.target }) {
            qualityTargets[index].isChecking = false
            if let succeeded {
                let date = now()
                qualityTargets[index].failedOnCurrentPath = !succeeded
                qualityTargets[index].summary = windows[probe.target, default: QualityWindow()].update(
                    at: date, adding: .init(date: date, succeeded: succeeded, latency: milliseconds))
                refreshQualitySummary()
            }
        }
        dispatchProbes()
        configure()
    }

    private func refreshQualitySummary() {
        var latest = NetworkQualitySummary.empty
        var attempts = 0
        var successes = 0
        for target in qualityTargets {
            let row = target.summary
            attempts += row.attempts
            successes += row.successes
            if let date = row.lastCheckedAt, date >= latest.lastCheckedAt ?? .distantPast { latest = row }
        }
        let summary = NetworkQualitySummary(attempts: attempts, successes: successes,
                                            lastLatencyMilliseconds: latest.lastLatencyMilliseconds,
                                            lastCheckedAt: latest.lastCheckedAt, lastSucceeded: latest.lastSucceeded)
        if summary != quality { quality = summary }
    }

    private func expireQualitySamples() {
        let date = now()
        var changed = false
        for i in qualityTargets.indices {
            let id = qualityTargets[i].id
            guard let expiry = windows[id]?.nextExpiry, expiry <= date else { continue }
            if let summary = windows[id]?.update(at: date) {
                qualityTargets[i].summary = summary
                changed = true
                if summary.attempts == 0 { qualityTargets[i].failedOnCurrentPath = false }
            }
        }
        if changed { refreshQualitySummary() }
    }

    // A single sleeping task drives all periodic rounds and individual sample expirations.
    // A manually collected sample also ages out when periodic monitoring is off.
    private func scheduleQualityWake() {
        let expiry = windows.values.compactMap(\.nextExpiry).min()
        let deadline = started && !sleeping ? [nextRound, expiry].compactMap { $0 }.min() : nil
        guard nextWake != deadline else { return }
        nextWake = deadline
        qualityTask?.cancel()
        qualityTask = nil
        guard let deadline else { return }
        let delay = max(0, deadline.timeIntervalSince(now()))
        qualityTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(500)) } catch { return }
            self?.handleQualityWake()
        }
    }

    func handleQualityWake() {
        qualityTask?.cancel()
        qualityTask = nil
        nextWake = nil
        guard started, !sleeping else { return }
        if let nextRound, nextRound <= now() {
            self.nextRound = now().addingTimeInterval(Double(qualityIntervalSeconds))
            checkAllQualityTargets()
        }
        expireQualitySamples()
        updateMenuStatus()
        scheduleQualityWake()
    }
}
