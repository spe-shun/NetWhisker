import Foundation
import Network
import Testing
@testable import NetWhiskerCore

private final class DashboardPathObserver: DashboardNetworkObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var status: NWPath.Status?
    var lastPathStatus: NWPath.Status? {
        get { lock.withLock { status } }
        set { lock.withLock { status = newValue } }
    }
    func start() { lastPathStatus = nil }
    func stop() { lastPathStatus = nil }
}

@MainActor
private final class DashboardFixture {
    var reads: [Bool] = []
    var counterReads: [String] = []
    var observers = 0
    let observer = DashboardPathObserver()
    var path = DashboardNetworkPath(environment: .init(interfaceName: "en0", serviceName: "Wi-Fi", addresses: [],
                                                        gateways: [], dnsServers: []), trafficInterface: "en0", identity: ["A"])
    var counters: TrafficCounters? = .init(received: 10, sent: 20, uptime: 100)
    let suite = "test.network.dashboard." + UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: suite)!
    func model(request: @escaping @Sendable (URL) async throws -> Bool = { _ in Issue.record("Unexpected probe"); return false }) -> NetworkDashboardModel {
        NetworkDashboardModel(defaults: defaults, readPath: { includeEnvironment in
            self.reads.append(includeEnvironment)
            return self.path
        }, readCounters: {
            self.counterReads.append($0)
            return self.counters
        }, request: request, makeObserver: { _ in self.observers += 1; return self.observer }, now: Date.init)
    }
}

private actor DeferredDashboardProbes {
    private var awaiting: [URL: CheckedContinuation<Bool, Never>] = [:]
    func probe(_ url: URL) async -> Bool {
        await withCheckedContinuation { awaiting[url] = $0 }
    }
    func finish(_ url: URL, success: Bool) {
        awaiting.removeValue(forKey: url)?.resume(returning: success)
    }
    func saw(_ url: URL) -> Bool { awaiting[url] != nil }
}

private final class DashboardProbeProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host == "quality.test", request.httpMethod == "HEAD",
              let status = Int(url.lastPathComponent),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite
struct NetworkDashboardTests {
    @Test @MainActor func menuUsesConfirmedPathAndActualCaptureMode() {
        let fixture = DashboardFixture()
        let model = fixture.model()
        defer { model.stop(); fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        model.start()
        #expect(model.menuStatus == .pending)
        fixture.observer.lastPathStatus = .requiresConnection
        model.refreshPath()
        #expect(model.menuStatus == .pending)

        fixture.observer.lastPathStatus = .satisfied
        model.refreshPath()
        #expect(model.menuStatus == .active)
        model.setWindowVisible(true)
        model.sampleTraffic(interface: "en0")
        model.setWindowVisible(false)
        #expect(model.traffic == nil && model.menuStatus == .active)
        fixture.path = SystemNetworkDashboard.path(from: [:])
        model.refreshPath()
        #expect(model.menuStatus == .active)
        fixture.observer.lastPathStatus = .unsatisfied
        model.refreshPath()
        #expect(model.menuStatus == .offline)

        model.environmentEnabled = false
        #expect(model.menuStatus == .paused)
        model.setWindowVisible(true)
        #expect(model.menuStatus == .pending)
        fixture.observer.lastPathStatus = .satisfied
        model.refreshPath()
        #expect(model.environment == nil && model.menuStatus == .active)
        model.setSleeping(true)
        #expect(model.menuStatus == .paused)
        model.setSleeping(false)
        #expect(model.menuStatus == .pending)
    }

    @Test @MainActor func lastTargetFailureOnlyMarksThatPath() async throws {
        let f = DashboardFixture()
        let control = DeferredDashboardProbes()
        let model = f.model { await control.probe($0) }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let url = URL(string: "https://health.test/")!
        model.start()
        f.observer.lastPathStatus = .satisfied
        model.refreshPath()
        #expect(model.setQualityTarget(url.absoluteString))
        model.qualityEnabled = true
        for _ in 0..<100 where !(await control.saw(url)) { try await Task.sleep(for: .milliseconds(5)) }
        await control.finish(url, success: false)
        for _ in 0..<100 where model.quality.lastSucceeded == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.menuStatus == .failed)
        f.observer.lastPathStatus = .unsatisfied
        model.refreshPath()
        #expect(model.menuStatus == .offline)
        for _ in 0..<100 where !(await control.saw(url)) { try await Task.sleep(for: .milliseconds(5)) }
        await control.finish(url, success: false)
        for _ in 0..<100 where model.quality.attempts != 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.menuStatus == .offline)
        f.observer.lastPathStatus = .satisfied
        model.refreshPath()
        #expect(model.quality.lastSucceeded == false && model.menuStatus == .active)
        for _ in 0..<100 where !(await control.saw(url)) { try await Task.sleep(for: .milliseconds(5)) }
        await control.finish(url, success: true)
        for _ in 0..<100 where model.quality.lastSucceeded != true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.menuStatus == .active && model.quality.successes == 1)
    }

    @Test @MainActor func switchesReallyControlCaptureAndPersist() {
        let fixture = DashboardFixture()
        let model = fixture.model()
        defer { model.stop(); fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        #expect(model.trafficMode == .whileVisible)
        #expect(!model.qualityEnabled)
        model.environmentEnabled = false
        model.start()
        #expect(fixture.observers == 0)
        #expect(fixture.reads.isEmpty && fixture.counterReads.isEmpty)
        model.setWindowVisible(true)
        #expect(fixture.observers == 1)
        #expect(fixture.reads == [false] && fixture.counterReads == ["en0"])
        #expect(model.environment == nil)
        model.environmentEnabled = true
        #expect(fixture.reads.last == true && model.environment?.interfaceName == "en0")
        model.trafficMode = .off
        model.sampleTraffic(interface: "en0")
        #expect(fixture.counterReads.count == 1)
        model.setWindowVisible(false)
        model.trafficMode = .always
        #expect(fixture.counterReads.count == 2)
        #expect(model.setQualityTarget("https://example.test/ok"))
        #expect(!model.setQualityTarget("http://example.test/"))
        #expect(!model.setQualityTarget("https://user:pass@example.test/secret"))
        #expect(!model.setQualityTarget("https://example.test/#secret"))
        #expect(!model.setQualityTarget("https://example.test:999999999999999999999999/"))
        #expect(model.qualityTarget == "https://example.test/ok")
        model.stop()
        model.qualityEnabled = true
        let reopened = fixture.model()
        #expect(reopened.trafficMode == .always && reopened.environmentEnabled && reopened.qualityEnabled)
        #expect(reopened.qualityTarget == "https://example.test/ok")
        #expect(reopened.setQualityTarget("") && !reopened.qualityEnabled)
    }

    @Test @MainActor func counterDeltasIgnoreResetsSleepAndHandoffs() {
        let f = DashboardFixture()
        let model = f.model()
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        model.setWindowVisible(true)
        model.start()
        f.counters = .init(received: 2010, sent: 1020, uptime: 102)
        model.sampleTraffic(interface: "en0")
        #expect(model.traffic?.downloadBytesPerSecond == 1000)
        #expect(model.traffic?.uploadBytesPerSecond == 500)
        f.counters = .init(received: 0, sent: 0, uptime: 103)
        model.sampleTraffic(interface: "en0")
        #expect(model.trafficHistory.isEmpty && model.traffic == nil)
        for n in 1...40 {
            f.counters = .init(received: UInt64(n), sent: UInt64(n), uptime: 103 + Double(n))
            model.sampleTraffic(interface: "en0")
        }
        #expect(model.trafficHistory.count == 30)
        f.counters = .init(received: 9999, sent: 9999, uptime: 501)
        model.sampleTraffic(interface: "en0")
        #expect(model.traffic == nil)
        model.setSleeping(true)
        let reads = f.counterReads.count
        model.refreshPath()
        model.sampleTraffic(interface: "en0")
        #expect(f.counterReads.count == reads && model.environment == nil)
        model.setSleeping(false)
        #expect(f.counterReads.count == reads + 1 && model.traffic == nil)
        f.path = DashboardNetworkPath(environment: f.path.environment, trafficInterface: "en7", identity: ["B"])
        model.refreshPath()
        #expect(f.counterReads.last == "en7" && model.trafficHistory.isEmpty)
        model.sampleTraffic(interface: "en0")
        #expect(f.counterReads.last == "en7")
        model.setWindowVisible(false)
        #expect(model.trafficHistory.isEmpty && model.traffic == nil)
    }

    @Test @MainActor func widgetKeepsOnlyAValidPausedSample() {
        let f = DashboardFixture()
        let model = f.model()
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        model.environmentEnabled = false
        model.setWindowVisible(true)
        model.start()
        f.counters = .init(received: 20, sent: 30, uptime: 102)
        model.sampleTraffic(interface: "en0")
        let lastSample = model.traffic
        #expect(lastSample != nil)
        model.setWindowVisible(false)
        #expect(model.traffic == nil && model.widgetTraffic == lastSample)
        f.path = DashboardNetworkPath(environment: f.path.environment, trafficInterface: "en0", identity: ["newWiFi"])
        model.setWindowVisible(true)
        #expect(model.widgetTraffic == nil)
        f.counters = .init(received: 40, sent: 50, uptime: 104)
        model.sampleTraffic(interface: "en0")
        model.setWindowVisible(false)
        #expect(model.widgetTraffic != nil)
        model.trafficMode = .off
        #expect(model.widgetTraffic == nil)
        model.trafficMode = .always
        f.counters = .init(received: 60, sent: 70, uptime: 106)
        model.sampleTraffic(interface: "en0")
        #expect(model.widgetTraffic != nil)
        model.setSleeping(true)
        #expect(model.widgetTraffic == nil)
    }

    @Test func choosesOnePhysicalCarrierUnderVPN() {
        let values: [String: [String: Any]] = [
            "State:/Network/Global/IPv4": ["PrimaryInterface": "utun3", "PrimaryService": "vpn"],
            "State:/Network/Service/vpn/IPv4": ["Addresses": ["192.0.2.10"], "Router": "192.0.2.1"],
            "State:/Network/Global/DNS": ["ServerAddresses": ["192.0.2.53"]],
            "Setup:/Network/Global/IPv4": ["ServiceOrder": ["vpn", "unplugged", "wifi", "lan"]],
            "Setup:/Network/Service/unplugged/Interface": ["Hardware": "Ethernet", "DeviceName": "en4"],
            "Setup:/Network/Service/wifi/Interface": ["Hardware": "AirPort", "DeviceName": "en1"],
            "State:/Network/Service/wifi/IPv4": ["Addresses": ["192.0.2.4"], "InterfaceName": "en1"],
            "Setup:/Network/Service/lan/Interface": ["Hardware": "Ethernet", "DeviceName": "en2"],
            "State:/Network/Service/lan/IPv6": ["Addresses": ["2001:db8::1"], "InterfaceName": "en2"]
        ]
        let path = SystemNetworkDashboard.path(from: values)
        #expect(path.trafficInterface == "en1")
        #expect(path.environment.interfaceName == "utun3")
        #expect(path.environment.gateways == ["192.0.2.1"])
        #expect(path.environment.dnsServers == ["192.0.2.53"])
        let offline = SystemNetworkDashboard.path(from: [:])
        #expect(offline.trafficInterface == nil && offline.environment.interfaceName == nil)
        var ipv6Only = values
        ipv6Only.removeValue(forKey: "State:/Network/Global/IPv4")
        ipv6Only["State:/Network/Global/IPv6"] = ["PrimaryInterface": "en2", "PrimaryService": "lan"]
        let v6 = SystemNetworkDashboard.path(from: ipv6Only)
        #expect(v6.trafficInterface == "en2" && v6.environment.addresses == ["2001:db8::1"])
    }

    @Test func headProbeOnlyCountsSuccessfulHTTPResponses() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardProbeProtocol.self]
        for status in [200, 204, 301, 401, 405, 503] {
            let url = URL(string: "https://quality.test/" + String(status))!
            let success = try await HTTPQualityProbe.check(url, configuration: config)
            #expect(success == (200..<300).contains(status))
        }
    }

    @Test func windowExcludesExpiredAndUnfinishedChecks() {
        var window = QualityWindow()
        let start = Date(timeIntervalSinceReferenceDate: 10000)
        #expect(window.update(at: start).successRate == nil)
        _ = window.update(at: start, adding: .init(date: start, succeeded: true, latency: 20))
        let second = start.addingTimeInterval(60)
        let partial = window.update(at: second, adding: .init(date: second, succeeded: false, latency: 200))
        #expect(partial.successRate == 0.5 && partial.attempts == 2 && partial.lastSucceeded == false)
        #expect(partial.lastLatencyMilliseconds == nil)
        let expired = window.update(at: start.addingTimeInterval(3600))
        #expect(expired.successRate == 0 && expired.attempts == 1)
        #expect(window.update(at: start.addingTimeInterval(3660)) == .empty)
    }

    @Test @MainActor func ignoresLateProbeFromCancelledTarget() async throws {
        let f = DashboardFixture()
        let control = DeferredDashboardProbes()
        let model = f.model { await control.probe($0) }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let a = URL(string: "https://first.test/")!
        let b = URL(string: "https://second.test/")!
        model.start()
        #expect(model.setQualityTarget(a.absoluteString))
        model.qualityEnabled = true
        for _ in 0..<100 where !(await control.saw(a)) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await control.saw(a))
        #expect(model.setQualityTarget(b.absoluteString))
        for _ in 0..<100 where !(await control.saw(b)) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await control.saw(b))
        await control.finish(a, success: false)
        await control.finish(b, success: true)
        for _ in 0..<100 where model.quality.attempts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.quality.attempts == 1 && model.quality.successRate == 1 && model.quality.lastSucceeded == true)
        #expect(model.quality.lastLatencyMilliseconds != nil)
        model.qualityEnabled = false
        #expect(model.quality == .empty)
    }
}
