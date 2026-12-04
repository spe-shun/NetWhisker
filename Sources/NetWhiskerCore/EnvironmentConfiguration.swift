import Foundation
import SystemConfiguration

public enum EnvironmentConfiguration {
    public static func read() throws -> [EnvironmentGroup] {
        guard let store = SCDynamicStoreCreate(nil, "NetWhisker environment" as CFString, nil, nil) else {
            throw DNSConfigurationError.failure(NSLocalizedString("无法连接系统网络配置服务", comment: ""))
        }
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "State:/Network/Global/Proxies"]
        let patterns = ["State:/Network/Service/[^/]+/(IPv4|IPv6|DNS|DHCP)"]
        guard let values = SCDynamicStoreCopyMultiple(store, keys as CFArray, patterns as CFArray) as? [String: [String: Any]] else {
            throw DNSConfigurationError.failure(NSLocalizedString("无法读取系统网络配置", comment: ""))
        }

        let preferences = SCPreferencesCreate(nil, "NetWhisker environment" as CFString, nil)
        let set = preferences.flatMap(SCNetworkSetCopyCurrent)
        let services = set.flatMap { SCNetworkSetCopyServices($0) as? [SCNetworkService] } ?? []
        let order = set.flatMap { SCNetworkSetGetServiceOrder($0) as? [String] } ?? []
        var serviceNames: [String: String] = [:]
        for service in services {
            if let id = SCNetworkServiceGetServiceID(service) as String? {
                serviceNames[id] = SCNetworkServiceGetName(service) as String?
            }
        }

        var groups = ["IPv4", "IPv6"].map { family in
            route(family, state: values["State:/Network/Global/" + family] ?? [:], serviceNames: serviceNames)
        }
        var system = Fields()
        system.add(NSLocalizedString("网络位置", comment: ""), set.flatMap { SCNetworkSetGetName($0) as String? })
        system.add(NSLocalizedString("电脑名称", comment: ""), SCDynamicStoreCopyComputerName(store, nil) as String?)
        system.add(NSLocalizedString("本地主机名", comment: ""), SCDynamicStoreCopyLocalHostName(store) as String?)
        if !system.values.isEmpty {
            groups.append(EnvironmentGroup(id: "system.host", title: NSLocalizedString("本机", comment: ""), symbol: "desktopcomputer", fields: system.values))
        }
        let ranks = Dictionary(order.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: min)
        let serviceGroups = services.compactMap { service -> (rank: Int, group: EnvironmentGroup)? in
            guard let id = SCNetworkServiceGetServiceID(service) as String? else { return nil }
            return (ranks[id] ?? .max, serviceGroup(service, id: id, rank: ranks[id], state: values))
        }.sorted { lhs, rhs in
            lhs.rank == rhs.rank ? lhs.group.title.localizedStandardCompare(rhs.group.title) == .orderedAscending : lhs.rank < rhs.rank
        }
        groups.append(contentsOf: serviceGroups.map(\.group))
        if set == nil {
            groups.append(EnvironmentGroup(id: "service.unavailable", title: NSLocalizedString("网络服务", comment: ""), symbol: "network",
                                           summary: NSLocalizedString("未取得当前网络位置", comment: ""), fields: []))
        }

        let globalProxy = values["State:/Network/Global/Proxies"] ?? (SCDynamicStoreCopyProxies(store) as? [String: Any])
        if let globalProxy {
            groups.append(proxyGroup(id: "global", title: NSLocalizedString("系统代理", comment: ""), settings: globalProxy))
            if let scoped = globalProxy["__SCOPED__"] as? [String: [String: Any]] {
                for interface in scoped.keys.sorted() {
                    guard let settings = scoped[interface], !settings.isEmpty else { continue }
                    groups.append(proxyGroup(id: "interface." + interface, title: interface, settings: settings))
                }
            }
        } else {
            groups.append(EnvironmentGroup(id: "proxy.global", title: NSLocalizedString("系统代理", comment: ""), symbol: "arrow.triangle.branch",
                                           summary: NSLocalizedString("未取得配置", comment: ""), fields: []))
        }
        do {
            let resolvers = try SystemDNSReader.readResolvers()
            if resolvers.isEmpty {
                groups.append(EnvironmentGroup(id: "dns.empty", title: NSLocalizedString("DNS 解析器", comment: ""), symbol: "server.rack",
                                               summary: NSLocalizedString("无解析器记录", comment: ""), fields: []))
            } else {
                groups.append(contentsOf: resolvers.map(resolverGroup))
            }
        } catch {
            groups.append(EnvironmentGroup(id: "dns.read-error", title: NSLocalizedString("DNS 解析器", comment: ""), symbol: "exclamationmark.circle",
                                           summary: NSLocalizedString("读取失败", comment: ""), fields: [EnvironmentField(NSLocalizedString("原因", comment: ""), error.localizedDescription)]))
        }
        return groups
    }

    static func route(_ family: String, state: [String: Any], serviceNames: [String: String]) -> EnvironmentGroup {
        var fields = Fields()
        if let id = state["PrimaryService"] as? String { fields.add(NSLocalizedString("网络服务", comment: ""), serviceNames[id] ?? id) }
        let interface = state["PrimaryInterface"] as? String
        let gateway = state["Router"] as? String
        fields.add(NSLocalizedString("接口", comment: ""), interface)
        fields.add(NSLocalizedString("网关", comment: ""), gateway)
        return EnvironmentGroup(id: "route." + family.lowercased(), title: family + NSLocalizedString(" 默认路由", comment: ""), symbol: "arrow.triangle.branch",
                                summary: gateway ?? interface ?? (fields.values.isEmpty ? NSLocalizedString("无默认路由", comment: "") : nil), fields: fields.values)
    }

    private static func serviceGroup(_ service: SCNetworkService, id: String, rank: Int?,
                                     state: [String: [String: Any]]) -> EnvironmentGroup {
        let interface = SCNetworkServiceGetInterface(service)
        let interfaceName = interface.flatMap { SCNetworkInterfaceGetBSDName($0) as String? }
        let name = SCNetworkServiceGetName(service) as String? ?? interfaceName ?? id
        let prefix = "State:/Network/Service/" + id + "/"
        let status = SCNetworkServiceGetEnabled(service) ? NSLocalizedString("已启用", comment: "") : NSLocalizedString("已停用", comment: "")
        var fields = Fields()
        if let rank { fields.add(NSLocalizedString("服务顺序", comment: ""), String(rank)) }
        fields.add(NSLocalizedString("接口", comment: ""), interfaceName)
        fields.add(NSLocalizedString("接口类型", comment: ""), interface.flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? })
        for (family, kind) in [("IPv4", kSCNetworkProtocolTypeIPv4), ("IPv6", kSCNetworkProtocolTypeIPv6)] {
            let active = state[prefix + family] ?? [:]
            if let proto = SCNetworkServiceCopyProtocol(service, kind) {
                let config = SCNetworkProtocolGetConfiguration(proto) as? [String: Any]
                let method = (config?["ConfigMethod"] as? String).map(configurationMethod)
                fields.add(family + NSLocalizedString(" 配置", comment: ""), SCNetworkProtocolGetEnabled(proto) ? method : NSLocalizedString("已停用", comment: ""))
                if method == NSLocalizedString("手动", comment: "") {
                    fields.add(family + NSLocalizedString(" 配置地址", comment: ""), config?["Addresses"] as? [String])
                    fields.add(family + NSLocalizedString(" 配置网关", comment: ""), config?["Router"] as? String)
                }
            }
            fields.add(family + NSLocalizedString(" 地址", comment: ""), active["Addresses"] as? [String])
            fields.add(family + NSLocalizedString(" 网关", comment: ""), active["Router"] as? String)
            if family == "IPv4" { fields.add(NSLocalizedString("子网掩码", comment: ""), active["SubnetMasks"] as? [String]) }
            if family == "IPv6" { fields.add(NSLocalizedString("IPv6 前缀长度", comment: ""), (active["PrefixLength"] as? [NSNumber])?.map(\.stringValue)) }
            fields.add(family + NSLocalizedString(" 附加路由", comment: ""), (active["AdditionalRoutes"] as? [[String: Any]])?.compactMap(routeDestination))
            fields.add(family + NSLocalizedString(" 排除路由", comment: ""), (active["ExcludedRoutes"] as? [[String: Any]])?.compactMap(routeDestination))
        }
        if let proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS),
           SCNetworkProtocolGetEnabled(proto) {
            let dns = SCNetworkProtocolGetConfiguration(proto) as? [String: Any]
            let manual = dns?["ServerAddresses"] as? [String] ?? []
            fields.add(NSLocalizedString("DNS 配置", comment: ""), manual.isEmpty ? NSLocalizedString("自动", comment: "") : manual.joined(separator: "、"))
        }
        if let dns = state[prefix + "DNS"] {
            fields.add(NSLocalizedString("服务 DNS", comment: ""), dns["ServerAddresses"] as? [String])
            fields.add(NSLocalizedString("搜索域", comment: ""), dns["SearchDomains"] as? [String])
            fields.add(NSLocalizedString("匹配域", comment: ""), dns["SupplementalMatchDomains"] as? [String])
        }
        if let lease = state[prefix + "DHCP"] {
            if let server = lease["Option_54"] as? Data, server.count == 4 {
                fields.add(NSLocalizedString("DHCP 服务器", comment: ""), server.map(String.init).joined(separator: "."))
            }
            if let start = lease["LeaseStartTime"] as? Date {
                fields.add(NSLocalizedString("租约开始", comment: ""), start.formatted(date: .abbreviated, time: .standard))
            }
            if let expiry = lease["LeaseExpirationTime"] as? Date {
                fields.add(NSLocalizedString("租约到期", comment: ""), expiry.formatted(date: .abbreviated, time: .standard))
            }
        }
        return EnvironmentGroup(id: "service." + id, title: name, symbol: "network",
                                summary: [status, interfaceName].compactMap { $0 }.joined(separator: " · "), fields: fields.values)
    }

    private static func configurationMethod(_ value: String) -> String {
        switch value {
        case "Automatic": NSLocalizedString("自动", comment: "")
        case "Manual": NSLocalizedString("手动", comment: "")
        case "LinkLocal": NSLocalizedString("链路本地", comment: "")
        case "INFORM": NSLocalizedString("手动地址与 DHCP", comment: "")
        case "RouterAdvertisement": NSLocalizedString("路由器通告", comment: "")
        default: value
        }
    }

    private static func routeDestination(_ route: [String: Any]) -> String? {
        guard let destination = route["DestinationAddress"] as? String else { return nil }
        let mask = route["SubnetMask"] as? String ?? (route["PrefixLength"] as? NSNumber)?.stringValue
        let network = mask.map { destination + "/" + $0 } ?? destination
        return (route["GatewayAddress"] as? String).map { network + " → " + $0 } ?? network
    }

    static func resolverGroup(_ resolver: DNSResolver) -> EnvironmentGroup {
        var fields = Fields()
        fields.add(NSLocalizedString("作用范围", comment: ""), NSLocalizedString(resolver.section, comment: ""))
        fields.add(NSLocalizedString("匹配域", comment: ""), resolver.domain)
        fields.add(NSLocalizedString("接口", comment: ""), resolver.interfaceName)
        fields.add(NSLocalizedString("接口索引", comment: ""), resolver.interfaceIndex.map(String.init))
        fields.add(NSLocalizedString("服务标识", comment: ""), resolver.serviceIdentifier)
        fields.add(NSLocalizedString("服务器", comment: ""), resolver.nameservers)
        fields.add(NSLocalizedString("端口", comment: ""), resolver.port.map(String.init))
        fields.add(NSLocalizedString("查询超时", comment: ""), resolver.timeoutSeconds.map { String(format: NSLocalizedString("%1$@ 秒", comment: ""), "\($0)") })
        fields.add(NSLocalizedString("可达状态", comment: ""), resolver.reachability)
        fields.add(NSLocalizedString("搜索域", comment: ""), resolver.searchDomains)
        fields.add(NSLocalizedString("查询顺序", comment: ""), resolver.order.map(String.init))
        fields.add(NSLocalizedString("选项", comment: ""), resolver.options)
        fields.add(NSLocalizedString("标志", comment: ""), resolver.flags)
        let title = resolver.domain ?? resolver.interfaceName ?? (resolver.section == "默认" ? NSLocalizedString("默认解析器", comment: "") : NSLocalizedString(resolver.section, comment: "") + NSLocalizedString("解析器", comment: ""))
        return EnvironmentGroup(id: "dns." + resolver.id, title: title, symbol: "server.rack",
                                summary: resolver.nameservers.first ?? resolver.options, fields: fields.values)
    }

    static func proxyGroup(id: String, title: String, settings: [String: Any]) -> EnvironmentGroup {
        var fields = Fields()
        var enabled: [String] = []
        for kind in ["HTTP", "HTTPS", "SOCKS", "FTP", "RTSP", "Gopher"] {
            guard (settings[kind + "Enable"] as? NSNumber)?.boolValue == true else { continue }
            enabled.append(kind)
            let endpoint = (settings[kind + "Proxy"] as? String).flatMap { proxyEndpoint($0, port: settings[kind + "Port"] as? NSNumber) }
            fields.add(kind, endpoint ?? NSLocalizedString("已启用", comment: ""))
        }
        if (settings["ProxyAutoConfigEnable"] as? NSNumber)?.boolValue == true {
            enabled.append("PAC")
            let address = (settings["ProxyAutoConfigURLString"] as? String).flatMap(redactedPAC)
            fields.add(NSLocalizedString("自动代理配置", comment: ""), address ?? NSLocalizedString("已启用", comment: ""))
        }
        if (settings["ProxyAutoDiscoveryEnable"] as? NSNumber)?.boolValue == true {
            enabled.append(NSLocalizedString("自动发现", comment: ""))
            fields.add(NSLocalizedString("自动发现代理", comment: ""), NSLocalizedString("已启用", comment: ""))
        }
        fields.add(NSLocalizedString("代理例外", comment: ""), settings["ExceptionsList"] as? [String])
        if let exclude = settings["ExcludeSimpleHostnames"] as? NSNumber {
            fields.add(NSLocalizedString("排除简单主机名", comment: ""), exclude.boolValue ? NSLocalizedString("是", comment: "") : NSLocalizedString("否", comment: ""))
        }
        return EnvironmentGroup(id: "proxy." + id, title: title, symbol: "arrow.triangle.branch",
                                summary: enabled.isEmpty ? NSLocalizedString("未启用", comment: "") : enabled.joined(separator: " · "), fields: fields.values)
    }

    private static func proxyEndpoint(_ raw: String, port: NSNumber?) -> String? {
        // Display only a host and port. A malformed authority must never fall back to the original text.
        let numeric = IPAddress(raw)
        let authority = numeric?.family == "IPv6" ? "http://[" + raw + "]" : raw.contains("://") ? raw : "http://" + raw
        guard let url = URLComponents(string: authority), let host = url.host, validHost(host) else { return nil }
        let endpoint = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
        return (port?.intValue ?? url.port).map { endpoint + ":" + String($0) } ?? endpoint
    }

    private static func validHost(_ host: String) -> Bool {
        !host.isEmpty && !host.contains { "@/?#".contains($0) || $0.isWhitespace }
    }

    private static func redactedPAC(_ raw: String) -> String? {
        guard var url = URLComponents(string: raw), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https":
            guard let host = url.host, validHost(host) else { return nil }
        case "file":
            guard url.path.hasPrefix("/"), url.host.map({ $0.isEmpty || validHost($0) }) ?? true else { return nil }
        default:
            return nil
        }
        url.user = nil
        url.password = nil
        url.query = nil
        url.fragment = nil
        return url.string
    }

    private struct Fields {
        var values: [EnvironmentField] = []

        mutating func add(_ label: String, _ text: String?) {
            if let text, !text.isEmpty { values.append(EnvironmentField(label, text)) }
        }
        mutating func add(_ label: String, _ strings: [String]?) {
            if let strings { add(label, strings.filter { !$0.isEmpty }.joined(separator: "、")) }
        }
    }
}
