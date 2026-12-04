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
        if action == .automatic {
            #expect(session.config["ServerAddresses"] == nil)
        } else {
            #expect(session.config["ServerAddresses"] as? [String] == action.manualServers)
        }
    }

    @Test func publicDNSPresetsKeepProviderAddressesTogether() {
        #expect(DNSWriteAction.allCases.count == 9)
        #expect(DNSWriteAction.allCases.allSatisfy { !$0.presetTitle.isEmpty && !$0.presetDescription.isEmpty })
        #expect(DNSWriteAction.ali.manualServers == ["223.5.5.5", "223.6.6.6"])
        #expect(DNSWriteAction.dnsPod.manualServers == ["119.29.29.29"])
        #expect(DNSWriteAction.cloudflare.manualServers == ["1.1.1.1", "1.0.0.1"])
        #expect(DNSWriteAction.google.manualServers == ["8.8.8.8", "8.8.4.4"])
        #expect(DNSWriteAction.quad9.manualServers == ["9.9.9.9", "149.112.112.112"])
        #expect(DNSWriteAction.cloudflareFamily.manualServers == ["1.1.1.3", "1.0.0.3"])
    }

    @Test func customDNSValidatesAndNormalizesBeforeAuthorization() throws {
        let servers = try DNSWriteAction.custom([" 9.9.9.9 ", "2001:0DB8::1", "2001:db8::1"]).validatedManualServers()
        #expect(servers == ["9.9.9.9", "2001:db8::1"])
        for values in [[], ["dns.example"], ["fe80::1%en0"], ["9.9.9.9\u{0}extra"]] {
            let session = MockDNSPreferencesSession()
            let result = DNSWriteTransaction.perform(session: session, serviceID: "wifi", action: .custom(values))
            #expect(result.status == .failed && session.events.isEmpty)
        }
    }

    @Test func currentAdapterDoesNotTargetATunnelOrGuessBetweenPhysicalServices() {
        let v4 = "State:/Network/Global/IPv4", v6 = "State:/Network/Global/IPv6"
        let wifi = ["PrimaryService": "wifi", "PrimaryInterface": "en0"]
        let lan = ["PrimaryService": "lan", "PrimaryInterface": "en1"]
        let vpn = ["PrimaryService": "vpn", "PrimaryInterface": "utun3"]
        let services = [NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0"),
                        NetworkServiceInfo(id: "lan", name: "Ethernet", interfaceName: "en1")]
        let wifiState = ["InterfaceName": "en0", "Addresses": ["192.0.2.11"]] as [String: Any]
        let lanState = ["InterfaceName": "en1", "Addresses": ["198.51.100.11"]] as [String: Any]
        let wifiKey = "State:/Network/Service/wifi/IPv4", lanKey = "State:/Network/Service/lan/IPv4"
        #expect(SystemDNSReader.adapterServiceID(in: [v4: wifi, v6: vpn], services: services) == "wifi")
        #expect(SystemDNSReader.primaryRoute(in: [v4: wifi, v6: vpn]).serviceID == nil)
        #expect(SystemDNSReader.adapterServiceID(in: [v4: wifi, v6: lan], services: services) == nil)
        #expect(SystemDNSReader.adapterServiceID(in: [v4: vpn, wifiKey: wifiState], services: services) == "wifi")
        #expect(SystemDNSReader.adapterServiceID(in: [v4: vpn, wifiKey: wifiState, lanKey: lanState], services: services) == nil)
        #expect(SystemDNSReader.adapterServiceID(in: [wifiKey: wifiState], services: services) == nil)
    }

    @Test func batchStagesAllTargetsAndCommitsOnceWithoutChangingTheirSearchDomains() {
        let session = MockDNSPreferencesSession(configs: [
            "wifi": ["ServerAddresses": ["8.8.8.8"], "SearchDomains": ["home.example"]],
            "lan": ["ServerAddresses": ["1.1.1.1"], "SearchDomains": ["internal.example"]]
        ])
        let result = DNSWriteTransaction.perform(session: session, serviceIDs: ["wifi", "lan"],
                                                 servers: DNSWriteAction.ali.manualServers, validateTarget: {})
        #expect(result.status == .applied)
        #expect(session.events == ["authorize", "lock", "read:wifi", "write:wifi", "read:lan", "write:lan", "commit", "apply", "unlock"])
        #expect(session.configs["wifi"]?["SearchDomains"] as? [String] == ["home.example"])
        #expect(session.configs["lan"]?["SearchDomains"] as? [String] == ["internal.example"])
        for config in session.configs.values {
            #expect(config["ServerAddresses"] as? [String] == DNSWriteAction.ali.manualServers)
        }
    }

    @Test func failureStagingSecondServiceCannotCommitTheFirstService() {
        let session = MockDNSPreferencesSession(failure: "write:lan", configs: ["wifi": [:], "lan": [:]])
        let result = DNSWriteTransaction.perform(session: session, serviceIDs: ["wifi", "lan"],
                                                 servers: DNSWriteAction.cloudflare.manualServers, validateTarget: {})
        #expect(result.status == .failed)
        #expect(session.events == ["authorize", "lock", "read:wifi", "write:wifi", "read:lan", "write:lan", "unlock"])
    }

    @Test(arguments: [1, 2, 3])
    func bulkScopeChangeIsRejectedAcrossTheAuthorizationAndCommitBoundaries(at comparison: Int) {
        let session = MockDNSPreferencesSession()
        var reads = 0
        let result = DNSWriteTransaction.perform(session: session, serviceIDs: ["wifi", "lan"], servers: []) {
            reads += 1
            if reads == comparison { throw DNSConfigurationError.systemServicesChanged }
        }
        #expect(result.status == .failed && !session.events.contains("commit"))
        #expect(reads == comparison)
        if comparison == 1 { #expect(session.events.isEmpty) }
    }

    @Test func systemReadbackRequiresEveryServiceToMatch() async {
        let wifi = NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0", manualServers: DNSWriteAction.ali.manualServers)
        let lan = NetworkServiceInfo(id: "lan", name: "Ethernet", interfaceName: "en1", manualServers: ["223.5.5.5"])
        let snapshot = DNSConfigurationSnapshot(services: [wifi, lan], resolvers: [], systemServiceIDs: ["wifi", "lan"],
                                                currentAdapterServiceID: "wifi")
        let controller = DNSConfigurationController(makeSession: { MockDNSPreferencesSession() }, readSnapshot: { snapshot },
                                                   readSystemServiceIDs: { ["wifi", "lan"] })
        let result = await controller.writeSystem(serviceIDs: ["wifi", "lan"], action: .ali)
        #expect(result.status == .verificationFailed)
        #expect(result.snapshot?.systemServices == [wifi, lan])
        let stale = await controller.writeSystem(serviceIDs: ["wifi"], action: .ali)
        #expect(stale.status == .failed)
        #expect(stale.message == DNSConfigurationError.systemServicesChanged.localizedDescription)
    }

    @Test func adapterWriteUsesSeparateGuardFromTheSystemDefaultService() async {
        let wifi = NetworkServiceInfo(id: "wifi", name: "Wi-Fi", interfaceName: "en0", manualServers: DNSWriteAction.google.manualServers)
        let vpn = NetworkServiceInfo(id: "vpn", name: "VPN", interfaceName: "utun9")
        let snapshot = DNSConfigurationSnapshot(services: [wifi, vpn], resolvers: [], primaryServiceID: "vpn",
                                                systemServiceIDs: ["wifi"], currentAdapterServiceID: "wifi")
        let controller = DNSConfigurationController(makeSession: { MockDNSPreferencesSession() }, readSnapshot: { snapshot },
                                                   readPrimaryServiceID: { "vpn" }, readCurrentAdapterServiceID: { "wifi" })
        #expect((await controller.writeCurrentAdapter(serviceID: "wifi", action: .google)).status == .applied)
        let stale = await controller.writeCurrentAdapter(serviceID: "vpn", action: .google)
        #expect(stale.status == .failed)
        #expect(stale.message == DNSConfigurationError.adapterChanged.localizedDescription)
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
    var configs: [String: [String: Any]]
    let failure: String?
    let cancelled: Bool
    init(failure: String? = nil, cancelled: Bool = false, configs: [String: [String: Any]] = [:]) {
        self.failure = failure; self.cancelled = cancelled; self.configs = configs
    }
    func step(_ name: String) throws {
        if failure == name { throw cancelled ? DNSConfigurationError.cancelled : .failure("mock \(name)") }
    }
    func authorize() throws { events.append("authorize"); try step("authorize") }
    func lock() throws { events.append("lock"); try step("lock") }
    func configuration(serviceID: String) throws -> [String: Any] {
        events.append("read:\(serviceID)")
        try step("read")
        return configs[serviceID] ?? config
    }
    func setConfiguration(_ configuration: [String: Any], serviceID: String) throws {
        events.append("write:\(serviceID)")
        try step("write")
        try step("write:\(serviceID)")
        configs[serviceID] = configuration
        config = configuration
    }
    func commit() throws { events.append("commit"); try step("commit") }
    func apply() throws { events.append("apply"); try step("apply") }
    func unlock() { events.append("unlock") }
}
