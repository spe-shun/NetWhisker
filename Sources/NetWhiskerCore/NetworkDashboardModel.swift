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

public struct NetworkQualitySummary: Equatable, Sendable {
    public let attempts: Int
    public let successes: Int
    public let lastLatencyMilliseconds: Double?
    public let lastCheckedAt: Date?
    public let lastSucceeded: Bool?
    public var successRate: Double? { attempts == 0 ? nil : Double(successes) / Double(attempts) }

    static let empty = Self(attempts: 0, successes: 0, lastLatencyMilliseconds: nil, lastCheckedAt: nil, lastSucceeded: nil)
}

struct QualityMeasurement {
    let date: Date
    let succeeded: Bool
    let latency: Double
}

struct QualityWindow {
    private var samples: [QualityMeasurement] = []

    mutating func update(at now: Date, adding sample: QualityMeasurement? = nil) -> NetworkQualitySummary {
        if let sample { samples.append(sample) }
        let cutoff = now.addingTimeInterval(-3600)
        samples.removeAll { $0.date <= cutoff || $0.date > now }
        let last = samples.last
        return NetworkQualitySummary(attempts: samples.count, successes: samples.count(where: \.succeeded),
                                     lastLatencyMilliseconds: last.flatMap { $0.succeeded ? $0.latency : nil },
                                     lastCheckedAt: last?.date, lastSucceeded: last?.succeeded)
    }
}

@MainActor @Observable
public final class NetworkDashboardModel {
    public private(set) var menuStatus: NetworkMenuStatus = .pending
    public private(set) var environment: NetworkEnvironmentSnapshot?
    public private(set) var traffic: NetworkTrafficRate?
    public private(set) var widgetTraffic: NetworkTrafficRate?
    public private(set) var trafficHistory: [NetworkTrafficRate] = []
    public private(set) var quality: NetworkQualitySummary = .empty
    public private(set) var qualityTarget: String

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
            let enabled = newValue && Self.targetURL(qualityTarget) != nil
            guard probeEnabled != enabled else { return }
            probeEnabled = enabled
            defaults.set(enabled, forKey: Keys.quality)
            if !enabled { clearQuality() }
            configure()
        }
    }

    private var probeEnabled: Bool
    private enum Keys {
        static let environment = "networkDashboard.environmentEnabled"
        static let traffic = "networkDashboard.trafficMode"
        static let quality = "networkDashboard.qualityEnabled"
        static let target = "networkDashboard.qualityTarget"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let readPath: (Bool) -> DashboardNetworkPath
    @ObservationIgnored private let readCounters: (String) -> TrafficCounters?
    @ObservationIgnored private let request: @Sendable (URL) async throws -> Bool
    @ObservationIgnored private let makeObserver: (@escaping @Sendable () -> Void) -> (any DashboardNetworkObserving)?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var started = false
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var path: DashboardNetworkPath?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var observer: (any DashboardNetworkObserving)?
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var trafficTask: Task<Void, Never>?
    @ObservationIgnored private var qualityTask: Task<Void, Never>?
    @ObservationIgnored private var widgetPathIdentity: [String]?
    @ObservationIgnored private var previousCounters: TrafficCounters?
    @ObservationIgnored private var activeInterval: Int?
    @ObservationIgnored private var results = QualityWindow()
    // The one-hour summary spans paths. The menu flag is scoped to the current path and target.
    @ObservationIgnored private var failedOnCurrentPath = false
    @ObservationIgnored private var lastPathStatus: NWPath.Status?

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, readPath: SystemNetworkDashboard.readPath,
                  readCounters: SystemNetworkDashboard.counters, request: HTTPQualityProbe.check,
                  makeObserver: { NetworkConfigurationMonitor(onChange: $0) }, now: Date.init)
    }

    init(defaults: UserDefaults, readPath: @escaping (Bool) -> DashboardNetworkPath,
         readCounters: @escaping (String) -> TrafficCounters?, request: @escaping @Sendable (URL) async throws -> Bool,
         makeObserver: @escaping (@escaping @Sendable () -> Void) -> (any DashboardNetworkObserving)?, now: @escaping () -> Date) {
        self.defaults = defaults
        self.readPath = readPath
        self.readCounters = readCounters
        self.request = request
        self.makeObserver = makeObserver
        self.now = now
        environmentEnabled = defaults.object(forKey: Keys.environment) as? Bool ?? true
        trafficMode = TrafficSamplingMode(rawValue: defaults.string(forKey: Keys.traffic) ?? "") ?? .whileVisible
        let storedTarget = defaults.string(forKey: Keys.target) ?? ""
        qualityTarget = storedTarget
        probeEnabled = defaults.bool(forKey: Keys.quality) && Self.targetURL(storedTarget) != nil
    }

    deinit {
        observer?.stop()
        updateTask?.cancel()
        trafficTask?.cancel()
        qualityTask?.cancel()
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

    public func setWindowVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        configure()
    }

    public func setSleeping(_ sleeping: Bool) {
        guard self.sleeping != sleeping else { return }
        self.sleeping = sleeping
        configure()
    }

    @discardableResult
    public func setQualityTarget(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.isEmpty || Self.targetURL(value) != nil else { return false }
        guard value != qualityTarget else { return true }
        qualityTarget = value
        defaults.set(value, forKey: Keys.target)
        if value.isEmpty { qualityEnabled = false }
        cancelProbe()
        clearQuality()
        configure()
        return true
    }

    static func targetURL(_ string: String) -> URL? {
        guard let parts = URLComponents(string: string),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              (parts.rangeOfPort == nil || (1...65535).contains(parts.port ?? 0))
        else { return nil }
        return parts.url
    }

    private var wantsTraffic: Bool { trafficMode == .always || (visible && trafficMode == .whileVisible) }
    private var keepWidgetSample: Bool { started && !sleeping && !visible && trafficMode == .whileVisible }
    private var wantsPath: Bool { started && !sleeping && (environmentEnabled || wantsTraffic || probeEnabled) }

    private func updateMenuStatus() {
        let next: NetworkMenuStatus
        if !started { next = .pending }
        else if !wantsPath { next = .paused }
        else {
            switch lastPathStatus {
            case .satisfied: next = probeEnabled && failedOnCurrentPath ? .failed : .active
            case .unsatisfied: next = .offline
            default: next = .pending
            }
        }
        if menuStatus != next { menuStatus = next }
    }

    private func configure() {
        guard wantsPath else {
            watching = false
            lastPathStatus = nil
            observer?.stop()
            observer = nil
            updateTask?.cancel()
            updateTask = nil
            stopTraffic(keepWidget: keepWidgetSample)
            cancelProbe()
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
            cancelProbe()
        }
        path = next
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
        if probeEnabled, let target = Self.targetURL(qualityTarget) {
            // An offline result is a valid failed attempt for this target.
            if qualityTask == nil { startProbe(target) }
        } else {
            cancelProbe()
        }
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
        guard let current, let previous = previousCounters,
              current.received >= previous.received, current.sent >= previous.sent,
              current.uptime > previous.uptime, current.uptime - previous.uptime <= 15 else {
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
        if trafficHistory.count == 30 { trafficHistory.removeFirst() }
        trafficHistory.append(rate)
    }

    private func cancelProbe() {
        failedOnCurrentPath = false
        qualityTask?.cancel()
        qualityTask = nil
    }

    private func clearQuality() {
        results = QualityWindow()
        if quality != .empty { quality = .empty }
    }

    private func startProbe(_ target: URL) {
        quality = results.update(at: now())
        let request = self.request
        qualityTask = Task { [weak self] in
            while !Task.isCancelled {
                let clock = ContinuousClock()
                let start = clock.now
                let succeeded: Bool?
                do { succeeded = try await request(target) }
                catch is CancellationError { succeeded = nil }
                catch let error as URLError where error.code == .cancelled { succeeded = nil }
                catch { succeeded = false }
                guard !Task.isCancelled else { return }
                let elapsed = start.duration(to: clock.now).components
                let milliseconds = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
                if let succeeded { self?.recordProbe(succeeded: succeeded, milliseconds: milliseconds) }
                do { try await Task.sleep(until: start.advanced(by: .seconds(60)), tolerance: .seconds(2), clock: clock) }
                catch { return }
                guard self != nil else { return }
            }
        }
    }

    private func recordProbe(succeeded: Bool, milliseconds: Double) {
        failedOnCurrentPath = !succeeded
        updateMenuStatus()
        let date = now()
        quality = results.update(at: date, adding: QualityMeasurement(date: date, succeeded: succeeded, latency: milliseconds))
    }
}
