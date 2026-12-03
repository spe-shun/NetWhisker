import Foundation
import Testing
@testable import NetWhiskerCore

@Suite("DNS configuration")
struct DNSConfigurationTests {
    @Test func parsesEveryResolverScopeWithoutInventingResponder() {
        let text = """
        DNS configuration
        resolver #1
          nameserver[0] : 127.0.0.1
          nameserver[1] : 2001:4860:4860::8888
          search domain[0] : example.com
          flags : Request A records, Request AAAA records
        resolver #2
          domain : local
          options : mdns
          order : 300000
        DNS configuration (for scoped queries)
        resolver #1
          nameserver[0] : 10.0.0.1
          if_index : 16 (en0)
          flags : Scoped, Request A records
        DNS configuration (for service-specific queries)
        resolver #1
          domain : example.org
          nameserver[0] : 10.8.0.1
          if_index : 29 (utun7)
        """
        let resolvers = DNSConfigurationParser.parse(text)
        #expect(resolvers.count == 4)
        #expect(Set(resolvers.map(\.id)).count == 4)
        #expect(resolvers[0].nameservers == ["127.0.0.1", "2001:4860:4860::8888"])
        #expect(resolvers[0].searchDomains == ["example.com"])
        #expect(resolvers[1].domain == "local")
        #expect(resolvers[1].options == "mdns")
        #expect(resolvers[1].order == 300000)
        #expect(resolvers[2].section == "按接口")
        #expect(resolvers[2].interfaceName == "en0")
        #expect(resolvers[3].section == "按服务")
        #expect(resolvers[3].interfaceName == "utun7")
    }

    @Test func ordinaryDNSExcludesSplitDomainsAndOtherScopesAndPreservesOrder() {
        let records: [DNSResolver] = [
            .init(id: "split", domain: "home.example", interfaceName: "utun3", nameservers: ["172.16.0.1"], flags: "Supplemental"),
            .init(id: "mdns", nameservers: ["224.0.0.251"], options: "mdns"),
            .init(id: "main", nameservers: ["fe80::1%en0", "192.0.2.53", "2001:db8::53", "network-unavailable"]),
            .init(id: "vpn-default", domain: ".", interfaceName: "utun3", nameservers: ["2001:db8:0:0::53", "192.0.2.54"]),
            .init(id: "scoped", section: "按接口", interfaceName: "en0", nameservers: ["192.0.2.1"]),
            .init(id: "by-service", section: "按服务", nameservers: ["192.0.2.2"])
        ]
        let snapshot = DNSConfigurationSnapshot(services: [], resolvers: records)
        #expect(snapshot.defaultDNSServers == ["fe80::1%en0", "192.0.2.53", "2001:db8::53", "192.0.2.54"])
        #expect(DNSConfigurationSnapshot(services: [], resolvers: [records[0], records[4]]).defaultDNSServers.isEmpty)
    }

    @Test func primaryRouteRequiresAnUnambiguousActiveServiceAcrossIPFamilies() {
        let v4 = "State:/Network/Global/IPv4", v6 = "State:/Network/Global/IPv6"
        let wifi = ["PrimaryService": "wifi", "PrimaryInterface": "en0"]
        let work = ["PrimaryService": "work", "PrimaryInterface": "en0"]
        #expect(SystemDNSReader.primaryRoute(in: [v6: wifi]).serviceID == "wifi")
        #expect(SystemDNSReader.primaryRoute(in: [v4: wifi, v6: wifi]).serviceID == "wifi")
        #expect(SystemDNSReader.primaryRoute(in: [v4: wifi, v6: work]).serviceID == nil)
        #expect(SystemDNSReader.primaryRoute(in: [v4: wifi, v6: ["PrimaryInterface": "en7"]]).serviceID == nil)
        #expect(SystemDNSReader.primaryRoute(in: [:]).serviceID == nil)
        let services = [NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0"),
                        NetworkServiceInfo(id: "work", name: "Office", interfaceName: "en0"),
                        NetworkServiceInfo(id: "off", name: "USB", interfaceName: "en7", isEnabled: false)]
        #expect(DNSConfigurationSnapshot(services: services, resolvers: [], primaryInterface: "en0").primaryService == nil)
        #expect(DNSConfigurationSnapshot(services: services, resolvers: [], primaryServiceID: "work").primaryService?.name == "Office")
        #expect(DNSConfigurationSnapshot(services: services, resolvers: [], primaryServiceID: "off").primaryService == nil)
    }

    @Test(arguments: [1, 2, 3])
    func stalePrimaryServiceIsRejectedBeforeAuthorizationAfterAuthorizationOrBeforeCommit(at comparison: Int) {
        let session = MockDNSPreferencesSession()
        var reads = 0
        let result = DNSWriteTransaction.perform(session: session, serviceID: "wifi", action: .loopback) {
            reads += 1
            if reads == comparison { throw DNSConfigurationError.primaryChanged }
        }
        #expect(result.status == .failed && !session.events.contains("commit") && !session.events.contains("apply"))
        #expect(reads == comparison)
        if comparison == 1 { #expect(session.events.isEmpty) }
        if comparison == 2 { #expect(session.events == ["authorize", "lock", "unlock"]) }
    }

    @Test func productionControllerRejectsStalePrimaryAndReturnsReplacementSnapshot() async {
        let updated = DNSConfigurationSnapshot(services: [.init(id: "lan", name: "Ethernet", interfaceName: "en7")],
                                               resolvers: [], primaryServiceID: "lan")
        let controller = DNSConfigurationController(makeSession: { MockDNSPreferencesSession() },
                                                   readSnapshot: { updated }, readPrimaryServiceID: { "lan" })
        let result = await controller.writePrimary(serviceID: "wifi", action: .loopback)
        #expect(result.status == .failed && result.snapshot?.primaryService?.id == "lan")
        #expect(result.message == DNSConfigurationError.primaryChanged.localizedDescription)
    }

    @Test func noDNSAndReadTimeDoNotInventChanges() {
        #expect(DNSConfigurationParser.parse("No DNS configuration available").isEmpty)
        let first = DNSConfigurationSnapshot(services: [], resolvers: [], readAt: Date(timeIntervalSince1970: 0))
        let second = DNSConfigurationSnapshot(services: [], resolvers: [], readAt: Date())
        #expect(first.fingerprint == second.fingerprint)
        let changed = DNSConfigurationSnapshot(services: [], resolvers: [], networkSignature: "new-route")
        #expect(first.fingerprint != changed.fingerprint)
    }

    @Test(arguments: DNSWriteAction.allCases)
    func changesOnlyServerAddresses(action: DNSWriteAction) {
        let session = MockDNSPreferencesSession()
        let result = DNSWriteTransaction.perform(session: session, serviceID: "stable-id", action: action)
        #expect(result.status == .applied)
        #expect(session.events == ["authorize", "lock", "read:stable-id", "write:stable-id", "commit", "apply", "unlock"])
        #expect(session.config["SearchDomains"] as? [String] == ["internal.example"])
        #expect(session.config["SupplementalMatchDomains"] as? [String] == ["corp.example"])
        #expect(session.config["ServerPort"] as? Int == 53)
        switch action {
        case .automatic: #expect(session.config["ServerAddresses"] == nil)
        case .loopback: #expect(session.config["ServerAddresses"] as? [String] == ["127.0.0.1"])
        case .dns114: #expect(session.config["ServerAddresses"] as? [String] == ["114.114.114.114"])
        }
    }

    @Test func cancelledAuthorizationCannotWrite() {
        let session = MockDNSPreferencesSession(failure: "authorize", cancelled: true)
        let result = DNSWriteTransaction.perform(session: session, serviceID: "id", action: .loopback)
        #expect(result.status == .cancelled)
        #expect(session.events == ["authorize"])
        #expect(session.config["ServerAddresses"] as? [String] == ["8.8.8.8"])
    }

    @Test(arguments: ["lock", "read", "write", "commit"])
    func failureBeforeSaveDoesNotApply(step: String) {
        let session = MockDNSPreferencesSession(failure: step)
        let result = DNSWriteTransaction.perform(session: session, serviceID: "id", action: .loopback)
        #expect(result.status == .failed)
        #expect(!session.events.contains("apply"))
        if step != "lock" { #expect(session.events.last == "unlock") }
    }

    @Test func reportsPartialSaveAndUnlocks() {
        let session = MockDNSPreferencesSession(failure: "apply")
        let result = DNSWriteTransaction.perform(session: session, serviceID: "id", action: .loopback)
        #expect(result.status == .savedButNotApplied)
        #expect(session.events.contains("commit"))
        #expect(session.events.last == "unlock")
    }

    @Test(arguments: DNSWriteAction.allCases)
    func controllerDetectsReadbackMismatch(action: DNSWriteAction) async {
        let controller = DNSConfigurationController(makeSession: { MockDNSPreferencesSession() }, readSnapshot: {
            DNSConfigurationSnapshot(services: [NetworkServiceInfo(id: "id", name: "Wi-Fi", interfaceName: "en0",
                manualServers: ["114.114.114.114", "8.8.8.8"])], resolvers: [])
        })
        let result = await controller.write(serviceID: "id", action: action)
        #expect(result.status == .verificationFailed)
        #expect(result.snapshot != nil)
    }

    @Test func primary114PresetReportsSavedAddressAndActualDefaultResolver() async {
        let service = NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0", manualServers: ["114.114.114.114"])
        let controller = DNSConfigurationController(makeSession: { MockDNSPreferencesSession() }, readSnapshot: {
            DNSConfigurationSnapshot(services: [service], resolvers: [DNSResolver(id: "default", nameservers: ["127.0.0.1"])],
                                     primaryServiceID: service.id)
        }, readPrimaryServiceID: { service.id })
        let result = await controller.writePrimary(serviceID: service.id, action: .dns114)
        #expect(result.status == .applied)
        #expect(result.message.contains("手动 DNS 已设为 114.114.114.114"))
        #expect(result.message.contains("系统默认 DNS：127.0.0.1"))
    }

    @Test func successfulReadbackReportsRemainingVPNResolver() async {
        let controller = DNSConfigurationController(makeSession: { MockDNSPreferencesSession() }, readSnapshot: {
            DNSConfigurationSnapshot(services: [NetworkServiceInfo(id: "id", name: "Wi-Fi", interfaceName: "en0")],
                resolvers: [DNSResolver(id: "vpn", interfaceName: "utun8", nameservers: ["127.0.0.1"])])
        })
        let result = await controller.write(serviceID: "id", action: .automatic)
        #expect(result.status == .applied)
        #expect(result.message.contains("127.0.0.1"))
        #expect(result.snapshot?.services.first?.manualServers.isEmpty == true)
    }

    @Test func readbackFailureIsNotSuccess() async {
        let controller = DNSConfigurationController(makeSession: { MockDNSPreferencesSession() }, readSnapshot: {
            throw DNSConfigurationError.failure("readback unavailable")
        })
        let result = await controller.write(serviceID: "id", action: .loopback)
        #expect(result.status == .verificationFailed)
        #expect(result.message.contains("readback unavailable"))
    }
}

private final class MockDNSPreferencesSession: DNSPreferencesSession {
    var config: [String: Any] = ["ServerAddresses": ["8.8.8.8"], "SearchDomains": ["internal.example"],
                               "SupplementalMatchDomains": ["corp.example"], "ServerPort": 53]
    var events: [String] = []
    let failure: String?
    let cancelled: Bool
    init(failure: String? = nil, cancelled: Bool = false) { self.failure = failure; self.cancelled = cancelled }
    func step(_ name: String) throws {
        if failure == name { throw cancelled ? DNSConfigurationError.cancelled : .failure("mock \(name)") }
    }
    func authorize() throws { events.append("authorize"); try step("authorize") }
    func lock() throws { events.append("lock"); try step("lock") }
    func configuration(serviceID: String) throws -> [String: Any] { events.append("read:\(serviceID)"); try step("read"); return config }
    func setConfiguration(_ configuration: [String: Any], serviceID: String) throws { events.append("write:\(serviceID)"); try step("write"); config = configuration }
    func commit() throws { events.append("commit"); try step("commit") }
    func apply() throws { events.append("apply"); try step("apply") }
    func unlock() { events.append("unlock") }
}
