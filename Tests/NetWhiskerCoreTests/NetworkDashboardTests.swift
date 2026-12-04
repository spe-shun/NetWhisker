import Darwin
import Foundation
import Network
import Testing
@testable import NetWhiskerCore

private final class DashboardPathObserver: DashboardNetworkObserving, @unchecked Sendable {
    var currentPath: NWPath? { nil }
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
    let environmentInspector = NetworkEnvironmentInspector { _ in
        NetworkEnvironmentDetails(configuration: [], interfaces: [])
    }
    let observer = DashboardPathObserver()
    var readMenuConnection: @Sendable (MenuConnectionTarget, NWInterface.InterfaceType?, Bool) async -> MenuConnectionDetails = { target, _, _ in
        MenuConnectionDetails(interfaceName: target.interfaceName, kind: .wifi, serviceName: nil,
                              linkMegabitsPerSecond: nil, ipv4: [], ipv6: [], isExpensive: false)
    }
    var path = DashboardNetworkPath(environment: .init(interfaceName: "en0", serviceName: "Wi-Fi", addresses: [],
                                                        gateways: [], dnsServers: []), trafficInterface: "en0", identity: ["A"])
    var counters: TrafficCounters? = .init(interfaceIndex: 1, received: 10, sent: 20, uptime: 100)
    var date = Date()
    let suite = "test.network.dashboard." + UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: suite)!
    func model(request: @escaping @Sendable (URL) async throws -> Bool = { _ in Issue.record("Unexpected probe"); return false }) -> NetworkDashboardModel {
        model(timedRequest: { url, _ in try await request(url) })
    }

    func model(timedRequest: @escaping @Sendable (URL, Int) async throws -> Bool) -> NetworkDashboardModel {
        NetworkDashboardModel(defaults: defaults, readPath: { includeEnvironment in
            self.reads.append(includeEnvironment)
            return self.path
        }, readCounters: {
            self.counterReads.append($0)
            return self.counters
        }, request: timedRequest, makeObserver: { _ in self.observers += 1; return self.observer },
           now: { self.date }, environmentInspector: environmentInspector, readMenuConnection: readMenuConnection)
    }
}

private actor DeferredDashboardProbes {
    private var awaiting: [URL: CheckedContinuation<Bool, Never>] = [:]
    private(set) var calls: [(URL, Int)] = []
    func probe(_ url: URL, timeout: Int = 8) async -> Bool {
        calls.append((url, timeout))
        return await withCheckedContinuation { awaiting[url] = $0 }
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
              request.timeoutInterval == 15, let status = Int(url.lastPathComponent),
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
    @Test @MainActor func menuConnectionReadsOnlyWhileMenuIsOpenAndRejectsAnObsoleteSnapshot() async throws {
        let fixture = DashboardFixture()
        let reader = DeferredMenuConnection()
        fixture.readMenuConnection = { target, _, _ in await reader.read(target.interfaceName) }
        func path(_ interface: String) -> DashboardNetworkPath {
            DashboardNetworkPath(environment: fixture.path.environment, trafficInterface: interface, identity: [interface],
                                 menuConnection: MenuConnectionTarget(interfaceName: interface, serviceName: nil, hardware: nil))
        }
        fixture.path = path("en0")
        let model = fixture.model()
        defer {
            model.stop()
            reader.finish("en0")
            reader.finish("en1")
            fixture.defaults.removePersistentDomain(forName: fixture.suite)
        }
        model.start()
        model.setWindowVisible(true, managementVisible: true)
        model.refreshPath()
        #expect(!model.isLoadingMenuConnection && reader.calls.isEmpty)

        model.setWindowVisible(true, managementVisible: true, menuVisible: true)
        try await waitUntil { reader.calls == ["en0"] }
        fixture.path = path("en1")
        model.refreshPath()
        try await waitUntil { reader.calls == ["en0", "en1"] }
        reader.finish("en0")
        await Task.yield()
        #expect(model.menuConnectionDetails == nil && model.isLoadingMenuConnection)
        reader.finish("en1")
        try await waitUntil { model.menuConnectionDetails?.interfaceName == "en1" }

        model.environmentEnabled = false
        #expect(model.menuConnectionDetails == nil && !model.isLoadingMenuConnection)
        model.refreshPath()
        #expect(reader.calls == ["en0", "en1"])
        model.setWindowVisible(true, managementVisible: true)
        model.environmentEnabled = true
        model.refreshPath()
        #expect(model.menuConnectionDetails == nil && !model.isLoadingMenuConnection)
        #expect(reader.calls == ["en0", "en1"])
    }

    @Test @MainActor func environmentDetailsRequireVisibleMainPageAndEnabledModule() {
        let fixture = DashboardFixture()
        let model = fixture.model()
        defer { model.stop(); fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        model.start()
        model.setEnvironmentPageOpen(true)
        model.setWindowVisible(true, managementVisible: false)
        model.refreshEnvironment()
        #expect(!model.environmentInspector.isLoading)
        model.setWindowVisible(true, managementVisible: true)
        #expect(model.environmentInspector.isLoading)
        model.environmentEnabled = false
        #expect(!model.environmentInspector.isLoading)
        model.environmentEnabled = true
        #expect(model.environmentInspector.isLoading)
        model.setSleeping(true)
        #expect(!model.environmentInspector.isLoading)
        model.setSleeping(false)
        #expect(model.environmentInspector.isLoading)
        model.setEnvironmentPageOpen(false)
        #expect(!model.environmentInspector.isLoading)
        model.refreshEnvironment()
        #expect(!model.environmentInspector.isLoading)
    }

    @Test @MainActor func menuUsesConfirmedPathAndActualCaptureMode() {
        let fixture = DashboardFixture()
        let model = fixture.model()
        model.trafficMode = .whileVisible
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

    @Test @MainActor func freshTrafficSamplingRunsInBackgroundAndHonorsPriorChoices() {
        let f = DashboardFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let model = f.model()
        model.environmentEnabled = false
        model.start()
        #expect(model.trafficMode == .always && f.counterReads == ["en0"])
        model.stop()
        for choice in [TrafficSamplingMode.off, .whileVisible] {
            model.trafficMode = choice
            let restored = f.model()
            restored.start()
            #expect(restored.trafficMode == choice && f.counterReads == ["en0"])
            restored.stop()
        }
    }

    @Test @MainActor func switchesReallyControlCaptureAndPersist() {
        let fixture = DashboardFixture()
        let model = fixture.model()
        defer { model.stop(); fixture.defaults.removePersistentDomain(forName: fixture.suite) }
        #expect(model.trafficMode == .always)
        model.trafficMode = .whileVisible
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

    @Test @MainActor func mibReaderKeepsFullWidthAndRechecksReusedIndices() throws {
        func record(_ name: String, received: UInt64, sent: UInt64) -> ifmibdata {
            var record = ifmibdata()
            withUnsafeMutableBytes(of: &record.ifmd_name) { $0.copyBytes(from: name.utf8) }
            record.ifmd_data.ifi_ibytes = received
            record.ifmd_data.ifi_obytes = sent
            return record
        }
        let received: UInt64 = (1 << 32) + 17
        let sent: UInt64 = (1 << 42) + 91
        var records = [UInt32(7): record("en0", received: received, sent: sent)]
        var index: UInt32 = 7
        var nameLookups = 0
        let reader = InterfaceTrafficReader(indexForName: { _ in nameLookups += 1; return index },
                                            readData: { records[$0] })
        let first = try #require(reader.counters(interface: "en0"))
        #expect(first.received == received && first.sent == sent && first.interfaceIndex == 7)
        records[7] = record("en0", received: received + 1, sent: sent + 37)
        let next = try #require(reader.counters(interface: "en0"))
        #expect(next.received - first.received == 1 && next.sent - first.sent == 37 && nameLookups == 1)

        records[7] = record("en1", received: 3, sent: 4)
        index = 9
        records[9] = record("en0", received: received + 50, sent: sent + 51)
        let replaced = try #require(reader.counters(interface: "en0"))
        #expect(replaced.interfaceIndex == 9 && replaced.received == received + 50 && nameLookups == 2)
        records[9] = nil
        index = 0
        #expect(reader.counters(interface: "en0") == nil)
        index = 11
        records[11] = record("en0", received: 1, sent: 2)
        #expect(reader.counters(interface: "en0")?.interfaceIndex == 11)
    }

    @Test @MainActor func ratesCrossFourGiBAndResetOnInterfaceReplacement() {
        let f = DashboardFixture()
        let boundary: UInt64 = 1 << 32
        f.counters = .init(interfaceIndex: 7, received: boundary - 13, sent: boundary + 102, uptime: 100)
        let model = f.model()
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        model.start()
        f.counters = .init(interfaceIndex: 7, received: boundary + 14, sent: boundary + 105, uptime: 102)
        model.sampleTraffic(interface: "en0")
        #expect(model.traffic?.downloadBytesPerSecond == 13.5 && model.traffic?.uploadBytesPerSecond == 1.5)
        f.counters = .init(interfaceIndex: 9, received: boundary + 300, sent: boundary + 401, uptime: 104)
        model.sampleTraffic(interface: "en0")
        #expect(model.traffic == nil && model.trafficHistory.isEmpty)
        f.counters = .init(interfaceIndex: 9, received: boundary + 312, sent: boundary + 423, uptime: 106)
        model.sampleTraffic(interface: "en0")
        #expect(model.traffic?.downloadBytesPerSecond == 6 && model.traffic?.uploadBytesPerSecond == 11)
    }

    @Test @MainActor func counterDeltasIgnoreResetsSleepAndHandoffs() {
        let f = DashboardFixture()
        let model = f.model()
        model.trafficMode = .whileVisible
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        model.setWindowVisible(true)
        model.start()
        f.counters = .init(interfaceIndex: 1, received: 2010, sent: 1020, uptime: 102)
        model.sampleTraffic(interface: "en0")
        #expect(model.traffic?.downloadBytesPerSecond == 1000)
        #expect(model.traffic?.uploadBytesPerSecond == 500)
        f.counters = .init(interfaceIndex: 1, received: 0, sent: 0, uptime: 103)
        model.sampleTraffic(interface: "en0")
        #expect(model.trafficHistory.isEmpty && model.traffic == nil)
        for n in 1...40 {
            f.date = f.date.addingTimeInterval(1)
            f.counters = .init(interfaceIndex: 1, received: UInt64(n), sent: UInt64(n), uptime: 103 + Double(n))
            model.sampleTraffic(interface: "en0")
        }
        #expect(model.trafficHistory.count == 40)
        f.counters = .init(interfaceIndex: 1, received: 9999, sent: 9999, uptime: 501)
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

    @Test @MainActor func trafficWindowsKeepOnlySamplesWithinTheirTimeLimits() {
        let f = DashboardFixture()
        let start = f.date
        let model = f.model()
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        model.start()

        func sample(at second: Int) {
            f.date = start.addingTimeInterval(Double(second))
            f.counters = .init(interfaceIndex: 1, received: UInt64(30 + second), sent: UInt64(50 + second),
                               uptime: 102 + Double(second))
            model.sampleTraffic(interface: "en0")
        }

        let offsets = [0, 1] + Array(stride(from: 12, through: 540, by: 12)) + [541, 552, 565, 580, 591, 600]
        for offset in offsets { sample(at: offset) }
        let times = offsets.map { start.addingTimeInterval(Double($0)) }
        #expect(model.trafficHistory.map(\.sampledAt) == times)
        #expect(model.menuTrafficHistory.map(\.sampledAt) == Array(times.suffix(7)))

        sample(at: 601)
        let updated = times + [f.date]
        #expect(model.trafficHistory.map(\.sampledAt) == Array(updated.dropFirst()))
        #expect(model.menuTrafficHistory.map(\.sampledAt) == Array(updated.suffix(7)))
    }

    @Test @MainActor func trafficHistoryStartsOverAfterWallClockDiscontinuities() {
        let f = DashboardFixture()
        let start = f.date
        let model = f.model()
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        model.start()

        func sample(at second: TimeInterval, tick: Int) {
            f.date = start.addingTimeInterval(second)
            f.counters = .init(interfaceIndex: 1, received: UInt64(10 + 20 * tick), sent: UInt64(20 + 20 * tick),
                               uptime: 100 + 2 * Double(tick))
            model.sampleTraffic(interface: "en0")
        }

        sample(at: 0, tick: 1)
        sample(at: 2, tick: 2)
        #expect(model.trafficHistory.count == 2)

        sample(at: -60, tick: 3)
        #expect(model.trafficHistory.map(\.sampledAt) == [f.date])
        #expect(model.traffic?.downloadBytesPerSecond == 10)

        sample(at: -58, tick: 4)
        #expect(model.trafficHistory.count == 2)

        sample(at: 60, tick: 5)
        #expect(model.trafficHistory.map(\.sampledAt) == [f.date])
        #expect(model.menuTrafficHistory == model.trafficHistory)
    }

    @Test @MainActor func widgetKeepsOnlyAValidPausedSample() {
        let f = DashboardFixture()
        let model = f.model()
        model.trafficMode = .whileVisible
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        model.environmentEnabled = false
        model.setWindowVisible(true)
        model.start()
        f.counters = .init(interfaceIndex: 1, received: 20, sent: 30, uptime: 102)
        model.sampleTraffic(interface: "en0")
        let lastSample = model.traffic
        #expect(lastSample != nil)
        model.setWindowVisible(false)
        #expect(model.traffic == nil && model.widgetTraffic == lastSample)
        f.path = DashboardNetworkPath(environment: f.path.environment, trafficInterface: "en0", identity: ["newWiFi"])
        model.setWindowVisible(true)
        #expect(model.widgetTraffic == nil)
        f.counters = .init(interfaceIndex: 1, received: 40, sent: 50, uptime: 104)
        model.sampleTraffic(interface: "en0")
        model.setWindowVisible(false)
        #expect(model.widgetTraffic != nil)
        model.trafficMode = .off
        #expect(model.widgetTraffic == nil)
        model.trafficMode = .always
        f.counters = .init(interfaceIndex: 1, received: 60, sent: 70, uptime: 106)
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
            "Setup:/Network/Service/vpn": ["UserDefinedName": "VPN"],
            "Setup:/Network/Service/unplugged/Interface": ["Hardware": "Ethernet", "DeviceName": "en4"],
            "Setup:/Network/Service/wifi": ["UserDefinedName": "Sample Wi-Fi"],
            "Setup:/Network/Service/wifi/Interface": ["Hardware": "AirPort", "DeviceName": "en1"],
            "State:/Network/Service/wifi/IPv4": ["Addresses": ["192.0.2.4"], "InterfaceName": "en1"],
            "Setup:/Network/Service/lan/Interface": ["Hardware": "Ethernet", "DeviceName": "en2"],
            "State:/Network/Service/lan/IPv6": ["Addresses": ["2001:db8::1"], "InterfaceName": "en2"]
        ]
        let path = SystemNetworkDashboard.path(from: values)
        #expect(path.trafficInterface == "en1")
        #expect(path.menuConnection == MenuConnectionTarget(interfaceName: "en1", serviceName: "Sample Wi-Fi", hardware: "AirPort"))
        #expect(path.environment.interfaceName == "utun3")
        #expect(path.environment.gateways == ["192.0.2.1"])
        #expect(path.environment.dnsServers == ["192.0.2.53"])
        let offline = SystemNetworkDashboard.path(from: [:])
        #expect(offline.trafficInterface == nil && offline.environment.interfaceName == nil && offline.menuConnection == nil)
        var ipv6Only = values
        ipv6Only.removeValue(forKey: "State:/Network/Global/IPv4")
        ipv6Only["State:/Network/Global/IPv6"] = ["PrimaryInterface": "en2", "PrimaryService": "lan"]
        let v6 = SystemNetworkDashboard.path(from: ipv6Only)
        #expect(v6.trafficInterface == "en2" && v6.environment.addresses == ["2001:db8::1"])
        #expect(v6.menuConnection?.hardware == "Ethernet")
        var noPhysicalCarrier = values
        noPhysicalCarrier.removeValue(forKey: "Setup:/Network/Global/IPv4")
        let tunnel = SystemNetworkDashboard.path(from: noPhysicalCarrier)
        #expect(tunnel.trafficInterface == nil)
        #expect(tunnel.menuConnection?.interfaceName == "utun3")
        #expect(tunnel.menuConnection?.serviceName == "VPN")
    }

    @Test func headProbeOnlyCountsSuccessfulHTTPResponses() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DashboardProbeProtocol.self]
        for status in [200, 204, 301, 401, 405, 503] {
            let url = URL(string: "https://quality.test/" + String(status))!
            let success = try await HTTPQualityProbe.check(url, timeoutSeconds: 15, configuration: config)
            #expect(success == (200..<300).contains(status))
            #expect(config.timeoutIntervalForRequest == 15 && config.timeoutIntervalForResource == 15)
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
        let completed = model.quality
        model.qualityEnabled = false
        #expect(model.quality == completed)
        f.date.addTimeInterval(3600)
        model.handleQualityWake()
        #expect(model.quality == .empty)
    }

    @Test @MainActor func migratesSingleTargetAndPreservesItsConsentAndIdentity() throws {
        for enabled in [false, true] {
            let f = DashboardFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suite) }
            f.defaults.set(" HTTPS://EXAMPLE.TEST:443 ", forKey: QualityTargetPreferences.legacyKey)
            f.defaults.set(enabled, forKey: "networkDashboard.qualityEnabled")
            let model = f.model()
            let first = try #require(model.qualityTargets.first)
            #expect(first.url.absoluteString == "https://example.test/" && model.qualityEnabled == enabled)
            #expect(f.defaults.object(forKey: QualityTargetPreferences.legacyKey) == nil)
            #expect(f.model().qualityTargets.first?.id == first.id)
            model.removeQualityTarget(first.id)
            #expect(f.model().qualityTargets.isEmpty && !f.model().qualityEnabled)
        }
        let f = DashboardFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        f.defaults.set("unapproved.test/health", forKey: QualityTargetPreferences.legacyKey)
        f.defaults.set(true, forKey: "networkDashboard.qualityEnabled")
        let model = f.model()
        #expect(model.qualityTargets.isEmpty && !model.qualityEnabled)
        try model.addQualityTarget("https://new.test")
        #expect(!f.model().qualityEnabled)
    }

    @Test @MainActor func acceptsBareDomainsDuringEditingOnly() throws {
        let f = DashboardFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suite) }
        let model = f.model()
        let id = try model.addQualityTarget(" Example.COM ")
        #expect(model.qualityTarget == "https://example.com/")
        #expect(throws: NetworkQualityTargetError.duplicateURL) { try model.addQualityTarget("https://EXAMPLE.com:443") }
        try model.updateQualityTarget(id, to: "Example.com:8443/health?full=true")
        #expect(model.qualityTarget == "https://example.com:8443/health?full=true")
        #expect(throws: NetworkQualityTargetError.duplicateURL) { try model.addQualityTarget("https://example.com:8443/health?full=true") }
        for value in ["http:", "http:443", "http:/host.test", "http://host.test", "ftp://host.test",
                      "//example.com/path", "user@example.com", "https://user:pass@example.com/",
                      "example.test/#section", "host.test:65536/path", "https://host.test:/path",
                      "host.test:invalid/path", "host.test:0/path", "incomplete"] {
            #expect(throws: NetworkQualityTargetError.invalidURL) { try model.addQualityTarget(value) }
        }
        #expect(!model.qualityEnabled)
    }

    @Test @MainActor func targetEditsUseCanonicalURLsAndKeepOtherSamples() async throws {
        let f = DashboardFixture()
        let model = f.model { url in url.host() != "bad.test" }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let bad = try model.addQualityTarget("HTTPS://BAD.Test:443")
        let good = try model.addQualityTarget("https://other.test/Path?Name=a%2Fb")
        #expect(throws: NetworkQualityTargetError.duplicateURL) { try model.addQualityTarget("https://bad.test/") }
        #expect(throws: NetworkQualityTargetError.duplicateURL) { try model.updateQualityTarget(good, to: "https://BAD.test/") }
        #expect(throws: NetworkQualityTargetError.invalidURL) { try model.updateQualityTarget(good, to: "https://user@bad.test/?x") }
        #expect(throws: NetworkQualityTargetError.invalidURL) { try model.addQualityTarget("http://bad.test") }
        #expect(f.model().qualityTargets.map(\.id) == [bad, good])
        #expect(f.model().qualityTargets.last?.url.absoluteString == "https://other.test/Path?Name=a%2Fb")
        model.start()
        f.observer.lastPathStatus = .satisfied
        model.refreshPath()
        model.qualityEnabled = true
        try await waitUntil { model.quality.attempts == 2 }
        #expect(model.quality.successRate == 0.5 && model.failedQualityTargets.map(\.id) == [bad])
        #expect(model.menuStatus == .failed && model.qualityTargets[0].summary.lastLatencyMilliseconds == nil)
        let goodSummary = model.qualityTargets[1].summary
        #expect(goodSummary.successRate == 1 && goodSummary.lastLatencyMilliseconds != nil)
        let revision = model.qualityConfigurationRevision
        try model.updateQualityTarget(good, to: "https://OTHER.test:443/Path?Name=a%2Fb")
        #expect(model.qualityConfigurationRevision == revision)
        try model.updateQualityTarget(bad, to: "https://fixed.test")
        #expect(model.qualityTargets[0].summary == .empty && model.qualityTargets[1].summary == goodSummary)
        try await waitUntil { model.quality.attempts == 2 }
        #expect(model.quality.successes == 2 && model.menuStatus == .active)
        let third = try model.addQualityTarget("https://third.test/")
        try await waitUntil { model.quality.attempts == 3 }
        model.removeQualityTarget(third)
        #expect(model.quality.attempts == 2 && model.qualityTargets[1].summary == goodSummary)
    }

    @Test @MainActor func manualChecksRespectHotConcurrencyAndTimeoutAndCoalesce() async throws {
        let f = DashboardFixture()
        let control = DeferredDashboardProbes()
        let model = f.model(timedRequest: { await control.probe($0, timeout: $1) })
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let urls = (0..<6).map { URL(string: "https://check.test/\($0)")! }
        for url in urls { try model.addQualityTarget(url.absoluteString) }
        model.environmentEnabled = false
        model.trafficMode = .off
        model.start()
        #expect(model.qualityIntervalSeconds == 60 && model.qualityTimeoutSeconds == 8 && model.qualityConcurrency == 2)
        #expect(!model.qualityEnabled && f.observers == 0)
        model.checkAllQualityTargets()
        model.checkAllQualityTargets()
        try await waitUntil { await control.calls.count == 2 }
        #expect(Set(await control.calls.map(\.0)) == Set(urls.prefix(2)))
        #expect(model.qualityTargets.allSatisfy { $0.isChecking })
        model.qualityConcurrency = 1
        model.qualityTimeoutSeconds = 3
        await control.finish(urls[0], success: true)
        try await waitUntil { model.quality.attempts == 1 }
        #expect(await control.calls.count == 2)
        model.qualityConcurrency = 4
        try await waitUntil { await control.calls.count == 5 }
        #expect(await control.calls.suffix(3).allSatisfy { $0.1 == 3 })
        model.qualityConcurrency = 1
        for url in urls[1...4] { await control.finish(url, success: url != urls[2]) }
        try await waitUntil { await control.saw(urls[5]) }
        await control.finish(urls[5], success: true)
        try await waitUntil { model.quality.attempts == 6 }
        #expect(model.quality.successes == 5 && !model.qualityEnabled && !model.qualityTargets.contains(where: \.isChecking))
        #expect(model.menuStatus == .paused)
        model.qualityIntervalSeconds = 900
        model.qualityIntervalSeconds = 1
        model.qualityTimeoutSeconds = 99
        model.qualityConcurrency = 9
        let restored = f.model()
        #expect(restored.qualityIntervalSeconds == 900 && restored.qualityTimeoutSeconds == 3 && restored.qualityConcurrency == 1)
        f.date.addTimeInterval(3600)
        model.handleQualityWake()
        #expect(model.quality == .empty && model.qualityTargets.allSatisfy { $0.summary == .empty })
        #expect(await control.calls.count == 6)
    }

    @Test @MainActor func intervalChangesOnlyScheduleTheNextRound() async throws {
        let f = DashboardFixture()
        let model = f.model { _ in true }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let id = try model.addQualityTarget("https://clock.test/")
        model.start()
        model.qualityEnabled = true
        try await waitUntil { model.quality.attempts == 1 }
        f.date.addTimeInterval(10)
        model.qualityIntervalSeconds = 300
        f.date.addTimeInterval(50)
        model.handleQualityWake()
        #expect(!model.qualityTargets[0].isChecking && model.quality.attempts == 1)
        model.checkQualityTarget(id)
        try await waitUntil { model.quality.attempts == 2 }
        f.date.addTimeInterval(250)
        model.handleQualityWake()
        try await waitUntil { model.quality.attempts == 3 }
    }

    @Test @MainActor func sleepAndPathChangesDropCancelledManualChecks() async throws {
        let f = DashboardFixture()
        let control = DeferredDashboardProbes()
        let model = f.model { await control.probe($0) }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let urls = ["first", "second", "queued"].map { URL(string: "https://\($0).test/")! }
        for url in urls { try model.addQualityTarget(url.absoluteString) }
        model.start()
        for sleep in [true, false] {
            model.checkAllQualityTargets()
            try await waitUntil { await control.calls.count == (sleep ? 2 : 4) }
            if sleep { model.setSleeping(true) }
            else {
                f.path = .init(environment: f.path.environment, trafficInterface: "en0", identity: ["changed"])
                model.refreshPath()
            }
            for url in urls.prefix(2) { await control.finish(url, success: false) }
            try await waitUntil { !model.qualityTargets.contains(where: \.isChecking) }
            model.setSleeping(false)
        }
        #expect(model.quality == .empty && model.failedQualityTargets.isEmpty)
        #expect(await control.calls.count == 4)
    }

    @Test @MainActor func pausingSchedulePreservesHistoryUntilExpiryAndDropsInflightWork() async throws {
        let f = DashboardFixture()
        let control = DeferredDashboardProbes()
        let model = f.model { await control.probe($0) }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let urls = ["one", "two"].map { URL(string: "https://\($0).test/")! }
        for url in urls { try model.addQualityTarget(url.absoluteString) }
        model.qualityConcurrency = 1
        model.start()
        f.observer.lastPathStatus = .satisfied
        model.refreshPath()
        model.qualityEnabled = true
        try await waitUntil { await control.saw(urls[0]) }
        await control.finish(urls[0], success: false)
        try await waitUntil { await control.saw(urls[1]) }
        #expect(model.menuStatus == .failed)
        model.qualityEnabled = false
        await control.finish(urls[1], success: false)
        #expect(model.menuStatus == .active && model.failedQualityTargets.isEmpty)
        #expect(model.quality.attempts == 1 && model.quality.successRate == 0)
        #expect(model.qualityTargets[1].summary == .empty)
        f.date.addTimeInterval(3599)
        model.handleQualityWake()
        #expect(model.quality.attempts == 1)
        f.date.addTimeInterval(1)
        model.handleQualityWake()
        #expect(model.quality == .empty && model.qualityTargets.allSatisfy { $0.summary == .empty })
        #expect(await control.calls.count == 2)
    }

    @Test @MainActor func timeoutAndSessionCancellationDoNotAbortTheRestOfTheQueue() async throws {
        let f = DashboardFixture()
        let model = f.model { url in
            switch url.lastPathComponent {
            case "timeout": throw URLError(.timedOut)
            case "cancel": throw URLError(.cancelled)
            default: return true
            }
        }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        for path in ["timeout", "cancel", "ok"] { try model.addQualityTarget("quality.test/" + path) }
        model.qualityConcurrency = 1
        model.start()
        model.checkAllQualityTargets()
        try await waitUntil { !model.qualityTargets.contains(where: \.isChecking) }
        #expect(model.qualityTargets.map { $0.summary.attempts } == [1, 0, 1])
        #expect(model.qualityTargets.map { $0.summary.lastSucceeded } == [false, nil, true])
        #expect(model.quality.successRate == 0.5)
    }

    @Test @MainActor func removesOnlyTheRequestedProbeInFlight() async throws {
        let f = DashboardFixture()
        let control = DeferredDashboardProbes()
        let model = f.model { await control.probe($0) }
        defer { model.stop(); f.defaults.removePersistentDomain(forName: f.suite) }
        let first = URL(string: "https://first.test/")!
        let second = URL(string: "https://second.test/")!
        let firstID = try model.addQualityTarget(first.absoluteString)
        let secondID = try model.addQualityTarget(second.absoluteString)
        model.start()
        model.checkQualityTarget(secondID)
        try await waitUntil { await control.saw(second) }
        #expect(await control.calls.map(\.0) == [second])
        model.checkAllQualityTargets()
        try await waitUntil { await control.saw(first) }
        model.removeQualityTarget(firstID)
        await control.finish(first, success: false)
        await control.finish(second, success: true)
        try await waitUntil { model.quality.attempts == 1 }
        #expect(model.qualityTargets.map(\.id) == [secondID] && model.quality.successRate == 1)
        #expect(await control.calls.count == 2)
    }

    @MainActor private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("等待离线请求完成超时")
    }
}

@MainActor
private final class DeferredMenuConnection {
    private(set) var calls: [String] = []
    private var pending: [String: CheckedContinuation<MenuConnectionDetails, Never>] = [:]

    func read(_ name: String) async -> MenuConnectionDetails {
        calls.append(name)
        return await withCheckedContinuation { pending[name] = $0 }
    }

    func finish(_ name: String) {
        pending.removeValue(forKey: name)?.resume(returning: MenuConnectionDetails(
            interfaceName: name, kind: .wifi, serviceName: nil, linkMegabitsPerSecond: nil,
            ipv4: [], ipv6: [], isExpensive: false))
    }
}
