import Foundation
import Testing
@testable import NetWhiskerCore

@Suite("Network environment configuration")
struct EnvironmentConfigurationTests {
    @Test func eachFamilyKeepsItsGatewayAndService() {
        let services = ["a": "Wi-Fi", "b": "Ethernet"]
        let v4 = EnvironmentConfiguration.route("IPv4", state: ["PrimaryService": "a", "PrimaryInterface": "en0", "Router": "192.0.2.1"], serviceNames: services)
        let v6 = EnvironmentConfiguration.route("IPv6", state: ["PrimaryService": "b", "PrimaryInterface": "en1", "Router": "fe80::1%en1"], serviceNames: services)
        #expect(v4.summary == "192.0.2.1")
        #expect(v4.fields.contains(EnvironmentField("网络服务", "Wi-Fi")))
        #expect(v6.summary == "fe80::1%en1")
        #expect(v6.fields.contains(EnvironmentField("接口", "en1")))
        let absent = EnvironmentConfiguration.route("IPv6", state: [:], serviceNames: services)
        #expect(absent.fields.isEmpty && absent.summary == "无默认路由")
    }

    @Test func proxyPresentsActiveModesAndRedactsCredentials() {
        let group = EnvironmentConfiguration.proxyGroup(id: "global", title: "系统代理", settings: [
            "HTTPEnable": true, "HTTPProxy": "http://person:secret@proxy.example:8000/unused",
            "HTTPSEnable": false, "HTTPSProxy": "unused.example",
            "SOCKSEnable": 1, "SOCKSProxy": "::1", "SOCKSPort": 9000,
            "ProxyAutoConfigEnable": true, "ProxyAutoConfigURLString": "https://person:secret@pac.example/config.pac?token=secret#secret",
            "ExceptionsList": ["*.example.invalid"], "ExcludeSimpleHostnames": true
        ])
        #expect(group.fields.contains(EnvironmentField("HTTP", "proxy.example:8000")))
        #expect(group.fields.contains(EnvironmentField("SOCKS", "[::1]:9000")))
        #expect(group.fields.contains(EnvironmentField("自动代理配置", "https://pac.example/config.pac")))
        #expect(group.fields.contains(EnvironmentField("代理例外", "*.example.invalid")))
        #expect(!group.fields.contains(where: { $0.label == "HTTPS" || $0.value.contains("secret") || $0.value.contains("person") }))

        let malformed = EnvironmentConfiguration.proxyGroup(id: "global", title: "系统代理", settings: [
            "HTTPEnable": true, "HTTPProxy": "person%40secret%40localhost",
            "ProxyAutoConfigEnable": true, "ProxyAutoConfigURLString": "https:person:secret@private"
        ])
        #expect(malformed.fields.allSatisfy { $0.value == "已启用" })
    }

    @Test func resolverDiagnosticsAreShownOnlyWhenReported() throws {
        let output = """
        DNS configuration (for service-specific queries)

        resolver #1
          if_index : 16 (utun2)
          service_identifier : 47
          nameserver[0] : 192.0.2.53
          port : 5353
          timeout : 5
          reach : 0x00000002 (Reachable)

        resolver #2
          if_index : 27
        """
        let records = DNSConfigurationParser.parse(output)
        try #require(records.count == 2)
        let first = records[0]
        #expect(first.interfaceIndex == 16 && first.interfaceName == "utun2")
        #expect(first.serviceIdentifier == "47" && first.port == 5353)
        #expect(first.timeoutSeconds == 5 && first.reachability == "0x00000002 (Reachable)")
        let fields = EnvironmentConfiguration.resolverGroup(first).fields
        #expect(fields.contains(EnvironmentField("接口索引", "16")))
        #expect(fields.contains(EnvironmentField("服务标识", "47")))
        #expect(fields.contains(EnvironmentField("端口", "5353")))
        #expect(fields.contains(EnvironmentField("查询超时", "5 秒")))
        #expect(fields.contains(EnvironmentField("可达状态", "0x00000002 (Reachable)")))

        let second = records[1]
        #expect(second.interfaceIndex == 27 && second.interfaceName == nil)
        #expect(EnvironmentConfiguration.resolverGroup(second).fields == [
            EnvironmentField("作用范围", "按服务"), EnvironmentField("接口索引", "27")
        ])
        let encoded = try JSONEncoder().encode(first)
        #expect(try JSONDecoder().decode(DNSResolver.self, from: encoded) == first)
    }

    @Test func oldResolverRecordsAndQueryFingerprintsRemainCompatible() throws {
        let oldJSON = #"{"flags":"","id":"默认-1","nameservers":["192.0.2.53"],"searchDomains":[],"section":"默认"}"#
        let old = try JSONDecoder().decode(DNSResolver.self, from: Data(oldJSON.utf8))
        #expect(old == DNSResolver(id: "默认-1", nameservers: ["192.0.2.53"]))
        let updated = DNSResolver(id: old.id, nameservers: old.nameservers, reachability: "0x00000002 (Reachable)",
                                  timeoutSeconds: 5, port: 5353, interfaceIndex: 16, serviceIdentifier: "47")
        let snapshot = DNSConfigurationSnapshot(services: [], resolvers: [updated])
        let legacyFingerprint = Data("[]".utf8).base64EncodedString() + ":" +
            Data(("[" + oldJSON + "]").utf8).base64EncodedString() + "::"
        #expect(snapshot.fingerprint == legacyFingerprint)
    }

    @Test func splitResolverPreservesDomainAndInterface() {
        let resolver = DNSResolver(id: "按接口-2", section: "按接口", domain: "corp.example", interfaceName: "utun5",
                                   nameservers: ["192.0.2.53", "2001:db8::53"], searchDomains: ["intranet.example"],
                                   flags: "Scoped", options: "edns0", order: 101000)
        let group = EnvironmentConfiguration.resolverGroup(resolver)
        #expect(group.id == "dns.按接口-2" && group.title == "corp.example")
        #expect(group.fields.contains(EnvironmentField("服务器", "192.0.2.53、2001:db8::53")))
        #expect(group.fields.contains(EnvironmentField("接口", "utun5")))
        #expect(group.fields.contains(EnvironmentField("查询顺序", "101000")))
    }
}
