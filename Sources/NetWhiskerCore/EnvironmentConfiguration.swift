import Foundation
import SystemConfiguration

public enum EnvironmentConfiguration {
    public static func read() throws -> [EnvironmentGroup] {
        guard let store = SCDynamicStoreCreate(nil, "NetWhisker environment" as CFString, nil, nil) else {
            throw DNSConfigurationError.failure("无法连接系统网络配置服务")
        }
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "State:/Network/Global/Proxies"]
        let patterns = ["State:/Network/Service/[^/]+/(IPv4|IPv6|DNS|DHCP)"]
        guard let values = SCDynamicStoreCopyMultiple(store, keys as CFArray, patterns as CFArray) as? [String: [String: Any]] else {
            throw DNSConfigurationError.failure("无法读取系统网络配置")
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
        system.add("网络位置", set.flatMap { SCNetworkSetGetName($0) as String? })
        system.add("电脑名称", SCDynamicStoreCopyComputerName(store, nil) as String?)
        system.add("本地主机名", SCDynamicStoreCopyLocalHostName(store) as String?)
        if !system.values.isEmpty {
            groups.append(EnvironmentGroup(id: "system.host", title: "本机", symbol: "desktopcomputer", fields: system.values))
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
            groups.append(EnvironmentGroup(id: "service.unavailable", title: "网络服务", symbol: "network",
                                           summary: "未取得当前网络位置", fields: []))
        }

        let globalProxy = values["State:/Network/Global/Proxies"] ?? (SCDynamicStoreCopyProxies(store) as? [String: Any])
        if let globalProxy {
            groups.append(proxyGroup(id: "global", title: "系统代理", settings: globalProxy))
            if let scoped = globalProxy["__SCOPED__"] as? [String: [String: Any]] {
                for interface in scoped.keys.sorted() {
                    guard let settings = scoped[interface], !settings.isEmpty else { continue }
                    groups.append(proxyGroup(id: "interface." + interface, title: interface, settings: settings))
                }
            }
        } else {
            groups.append(EnvironmentGroup(id: "proxy.global", title: "系统代理", symbol: "arrow.triangle.branch",
                                           summary: "未取得配置", fields: []))
        }
        do {
            let resolvers = try SystemDNSReader.readResolvers()
            if resolvers.isEmpty {
                groups.append(EnvironmentGroup(id: "dns.empty", title: "DNS 解析器", symbol: "server.rack",
                                               summary: "无解析器记录", fields: []))
            } else {
                groups.append(contentsOf: resolvers.map(resolverGroup))
            }
        } catch {
            groups.append(EnvironmentGroup(id: "dns.read-error", title: "DNS 解析器", symbol: "exclamationmark.circle",
                                           summary: "读取失败", fields: [EnvironmentField("原因", error.localizedDescription)]))
        }
        return groups
    }

    static func route(_ family: String, state: [String: Any], serviceNames: [String: String]) -> EnvironmentGroup {
        var fields = Fields()
        if let id = state["PrimaryService"] as? String { fields.add("网络服务", serviceNames[id] ?? id) }
        let interface = state["PrimaryInterface"] as? String
        let gateway = state["Router"] as? String
        fields.add("接口", interface)
        fields.add("网关", gateway)
        return EnvironmentGroup(id: "route." + family.lowercased(), title: family + " 默认路由", symbol: "arrow.triangle.branch",
                                summary: gateway ?? interface ?? (fields.values.isEmpty ? "无默认路由" : nil), fields: fields.values)
    }

    private static func serviceGroup(_ service: SCNetworkService, id: String, rank: Int?,
                                     state: [String: [String: Any]]) -> EnvironmentGroup {
        let interface = SCNetworkServiceGetInterface(service)
        let interfaceName = interface.flatMap { SCNetworkInterfaceGetBSDName($0) as String? }
        let name = SCNetworkServiceGetName(service) as String? ?? interfaceName ?? id
        let prefix = "State:/Network/Service/" + id + "/"
        let status = SCNetworkServiceGetEnabled(service) ? "已启用" : "已停用"
        var fields = Fields()
        if let rank { fields.add("服务顺序", String(rank)) }
        fields.add("接口", interfaceName)
        fields.add("接口类型", interface.flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? })
        for (family, kind) in [("IPv4", kSCNetworkProtocolTypeIPv4), ("IPv6", kSCNetworkProtocolTypeIPv6)] {
            let active = state[prefix + family] ?? [:]
            if let proto = SCNetworkServiceCopyProtocol(service, kind) {
                let config = SCNetworkProtocolGetConfiguration(proto) as? [String: Any]
                let method = (config?["ConfigMethod"] as? String).map(configurationMethod)
                fields.add(family + " 配置", SCNetworkProtocolGetEnabled(proto) ? method : "已停用")
                if method == "手动" {
                    fields.add(family + " 配置地址", config?["Addresses"] as? [String])
                    fields.add(family + " 配置网关", config?["Router"] as? String)
                }
            }
            fields.add(family + " 地址", active["Addresses"] as? [String])
            fields.add(family + " 网关", active["Router"] as? String)
            if family == "IPv4" { fields.add("子网掩码", active["SubnetMasks"] as? [String]) }
            if family == "IPv6" { fields.add("IPv6 前缀长度", (active["PrefixLength"] as? [NSNumber])?.map(\.stringValue)) }
            fields.add(family + " 附加路由", (active["AdditionalRoutes"] as? [[String: Any]])?.compactMap(routeDestination))
            fields.add(family + " 排除路由", (active["ExcludedRoutes"] as? [[String: Any]])?.compactMap(routeDestination))
        }
        if let proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS),
           SCNetworkProtocolGetEnabled(proto) {
            let dns = SCNetworkProtocolGetConfiguration(proto) as? [String: Any]
            let manual = dns?["ServerAddresses"] as? [String] ?? []
            fields.add("DNS 配置", manual.isEmpty ? "自动" : manual.joined(separator: "、"))
        }
        if let dns = state[prefix + "DNS"] {
            fields.add("服务 DNS", dns["ServerAddresses"] as? [String])
            fields.add("搜索域", dns["SearchDomains"] as? [String])
            fields.add("匹配域", dns["SupplementalMatchDomains"] as? [String])
        }
        if let lease = state[prefix + "DHCP"] {
            if let server = lease["Option_54"] as? Data, server.count == 4 {
                fields.add("DHCP 服务器", server.map(String.init).joined(separator: "."))
            }
            if let start = lease["LeaseStartTime"] as? Date {
                fields.add("租约开始", start.formatted(date: .abbreviated, time: .standard))
            }
            if let expiry = lease["LeaseExpirationTime"] as? Date {
                fields.add("租约到期", expiry.formatted(date: .abbreviated, time: .standard))
            }
        }
        return EnvironmentGroup(id: "service." + id, title: name, symbol: "network",
                                summary: [status, interfaceName].compactMap { $0 }.joined(separator: " · "), fields: fields.values)
    }

    private static func configurationMethod(_ value: String) -> String {
        switch value {
        case "Automatic": "自动"
        case "Manual": "手动"
        case "LinkLocal": "链路本地"
        case "INFORM": "手动地址与 DHCP"
        case "RouterAdvertisement": "路由器通告"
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
        fields.add("作用范围", resolver.section)
        fields.add("匹配域", resolver.domain)
        fields.add("接口", resolver.interfaceName)
        fields.add("接口索引", resolver.interfaceIndex.map(String.init))
        fields.add("服务标识", resolver.serviceIdentifier)
        fields.add("服务器", resolver.nameservers)
        fields.add("端口", resolver.port.map(String.init))
        fields.add("查询超时", resolver.timeoutSeconds.map { "\($0) 秒" })
        fields.add("可达状态", resolver.reachability)
        fields.add("搜索域", resolver.searchDomains)
        fields.add("查询顺序", resolver.order.map(String.init))
        fields.add("选项", resolver.options)
        fields.add("标志", resolver.flags)
        let title = resolver.domain ?? resolver.interfaceName ?? (resolver.section == "默认" ? "默认解析器" : resolver.section + "解析器")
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
            fields.add(kind, endpoint ?? "已启用")
        }
        if (settings["ProxyAutoConfigEnable"] as? NSNumber)?.boolValue == true {
            enabled.append("PAC")
            let address = (settings["ProxyAutoConfigURLString"] as? String).flatMap(redactedPAC)
            fields.add("自动代理配置", address ?? "已启用")
        }
        if (settings["ProxyAutoDiscoveryEnable"] as? NSNumber)?.boolValue == true {
            enabled.append("自动发现")
            fields.add("自动发现代理", "已启用")
        }
        fields.add("代理例外", settings["ExceptionsList"] as? [String])
        if let exclude = settings["ExcludeSimpleHostnames"] as? NSNumber {
            fields.add("排除简单主机名", exclude.boolValue ? "是" : "否")
        }
        return EnvironmentGroup(id: "proxy." + id, title: title, symbol: "arrow.triangle.branch",
                                summary: enabled.isEmpty ? "未启用" : enabled.joined(separator: " · "), fields: fields.values)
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
