import Foundation
import Security
import SystemConfiguration

public struct NetworkServiceInfo: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public let interfaceName: String
    public let manualServers: [String]
    public let isEnabled: Bool

    public init(id: String, name: String, interfaceName: String, manualServers: [String] = [], isEnabled: Bool = true) {
        self.id = id; self.name = name; self.interfaceName = interfaceName
        self.manualServers = manualServers; self.isEnabled = isEnabled
    }
}

public struct DNSResolver: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let section: String
    public let domain: String?
    public let interfaceName: String?
    public let nameservers: [String]
    public let searchDomains: [String]
    public let flags: String
    public let options: String?
    public let order: Int?
    public let reachability: String?
    public let timeoutSeconds: Int?
    public let port: Int?
    public let interfaceIndex: Int?
    public let serviceIdentifier: String?

    public init(id: String, section: String = "默认", domain: String? = nil, interfaceName: String? = nil,
                nameservers: [String] = [], searchDomains: [String] = [], flags: String = "", options: String? = nil, order: Int? = nil,
                reachability: String? = nil, timeoutSeconds: Int? = nil, port: Int? = nil,
                interfaceIndex: Int? = nil, serviceIdentifier: String? = nil) {
        self.id = id; self.section = section; self.domain = domain; self.interfaceName = interfaceName
        self.nameservers = nameservers; self.searchDomains = searchDomains; self.flags = flags
        self.options = options; self.order = order
        self.reachability = reachability
        self.timeoutSeconds = timeoutSeconds
        self.port = port
        self.interfaceIndex = interfaceIndex
        self.serviceIdentifier = serviceIdentifier
    }

    public var label: String {
        [section, domain, interfaceName].compactMap { $0 }.joined(separator: " · ")
    }
}

public struct DNSConfigurationSnapshot: Sendable, Equatable {
    public let services: [NetworkServiceInfo]
    public let resolvers: [DNSResolver]
    public let readAt: Date
    public let networkSignature: String
    public let primaryInterface: String?
    public let primaryServiceID: String?
    public let systemServices: [NetworkServiceInfo]
    public let currentAdapterService: NetworkServiceInfo?

    public var primaryService: NetworkServiceInfo? {
        guard let primaryServiceID else { return nil }
        return services.first { $0.id == primaryServiceID && $0.isEnabled }
    }

    /// The system-wide resolver entries for ordinary, unscoped lookups. A
    /// supplemental match domain, interface scope, or mDNS has its own routing.
    public let defaultDNSServers: [String]

    private static func defaultServers(in resolvers: [DNSResolver]) -> [String] {
        var seen = Set<String>()
        return resolvers.filter { resolver in
            let domain = resolver.domain ?? ""
            let flags = resolver.flags.lowercased()
            return resolver.section == "默认" && (domain.isEmpty || domain == ".") &&
                !flags.contains("scoped") && !flags.contains("service-specific") &&
                !(resolver.options?.lowercased().split(separator: " ").contains("mdns") ?? false)
        }.flatMap(\.nameservers).compactMap { IPAddress($0)?.value }.filter { seen.insert($0).inserted }
    }

    public init(services: [NetworkServiceInfo], resolvers: [DNSResolver], readAt: Date = Date(), networkSignature: String = "",
                primaryInterface: String? = nil, primaryServiceID: String? = nil,
                systemServiceIDs: Set<String>? = nil, currentAdapterServiceID: String? = nil) {
        self.services = services; self.resolvers = resolvers; self.readAt = readAt
        self.networkSignature = networkSignature
        self.primaryInterface = primaryInterface
        self.primaryServiceID = primaryServiceID
        let writable = services.filter { service in
            service.isEnabled && (systemServiceIDs?.contains(service.id) ?? service.interfaceName.hasPrefix("en"))
        }
        systemServices = writable
        let adapterID = systemServiceIDs == nil ? currentAdapterServiceID ?? primaryServiceID : currentAdapterServiceID
        currentAdapterService = writable.first { $0.id == adapterID }
        defaultDNSServers = Self.defaultServers(in: resolvers)
    }

    /// Excludes the read time, so opening the panel does not invalidate existing results.
    public var fingerprint: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let serviceData = (try? encoder.encode(services.sorted { $0.id < $1.id })) ?? Data()
        // Preserve persisted query identities when display-only diagnostics are added or updated.
        let configuration = resolvers.map {
            DNSResolver(id: $0.id, section: $0.section, domain: $0.domain, interfaceName: $0.interfaceName,
                        nameservers: $0.nameservers, searchDomains: $0.searchDomains, flags: $0.flags,
                        options: $0.options, order: $0.order)
        }
        let resolverData = (try? encoder.encode(configuration)) ?? Data()
        return serviceData.base64EncodedString() + ":" + resolverData.base64EncodedString() + ":" + networkSignature + ":" + (primaryInterface ?? "")
    }

    public var configuredServers: [String] {
        var seen = Set<String>()
        return resolvers.flatMap(\.nameservers).filter { seen.insert($0).inserted }
    }
}

/// Parses all resolver sections; it deliberately does not infer which server answered a query.
public enum DNSConfigurationParser {
    public static func parse(_ text: String) -> [DNSResolver] {
        var section = "默认"
        var resolvers: [DNSResolver] = []
        var number: String?
        var attributes: [String: String] = [:]
        var servers: [String] = []
        var search: [String] = []
        func flush() {
            guard let number else { return }
            let index = attributes["if_index"] ?? ""
            var interface: String?
            if let open = index.firstIndex(of: "("), let close = index[open...].firstIndex(of: ")") {
                interface = String(index[index.index(after: open)..<close])
            }
            resolvers.append(DNSResolver(id: "\(section)-\(number)", section: section, domain: attributes["domain"],
                interfaceName: interface, nameservers: servers, searchDomains: search, flags: attributes["flags"] ?? "",
                options: attributes["options"], order: attributes["order"].flatMap(Int.init), reachability: attributes["reach"],
                timeoutSeconds: attributes["timeout"].flatMap(Int.init), port: attributes["port"].flatMap(Int.init),
                interfaceIndex: Int(index.prefix(while: { $0.isNumber })), serviceIdentifier: attributes["service_identifier"]))
        }
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("DNS configuration") {
                flush(); number = nil
                section = line.contains("scoped") ? "按接口" : line.contains("service-specific") ? "按服务" : "默认"
            } else if line.hasPrefix("resolver #") {
                flush()
                number = String(line.dropFirst("resolver #".count))
                attributes.removeAll(keepingCapacity: true)
                servers.removeAll(keepingCapacity: true)
                search.removeAll(keepingCapacity: true)
            } else if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key.hasPrefix("nameserver[") { servers.append(value) }
                else if key.hasPrefix("search domain[") { search.append(value) }
                else { attributes[key] = value }
            }
        }
        flush()
        return resolvers
    }
}

public enum DNSWriteAction: CaseIterable, Sendable, Hashable {
    case automatic, loopback, dns114, ali, dnsPod, cloudflare, google, quad9, cloudflareFamily
    case custom([String])

    public static let allCases: [Self] = [.automatic, .loopback, .dns114, .ali, .dnsPod,
                                          .cloudflare, .google, .quad9, .cloudflareFamily]

    public var manualServers: [String] {
        switch self {
        case .automatic: []
        case .loopback: ["127.0.0.1"]
        case .dns114: ["114.114.114.114"]
        case .ali: ["223.5.5.5", "223.6.6.6"]
        case .dnsPod: ["119.29.29.29"]
        case .cloudflare: ["1.1.1.1", "1.0.0.1"]
        case .google: ["8.8.8.8", "8.8.4.4"]
        case .quad9: ["9.9.9.9", "149.112.112.112"]
        case .cloudflareFamily: ["1.1.1.3", "1.0.0.3"]
        case .custom(let servers): servers
        }
    }

    public var presetTitle: String {
        switch self {
        case .automatic: "默认（自动）"
        case .loopback: "本机回环"
        case .dns114: "114 DNS"
        case .ali: "阿里 DNS"
        case .dnsPod: "腾讯 DNSPod"
        case .cloudflare: "Cloudflare"
        case .google: "Google DNS"
        case .quad9: "Quad9"
        case .cloudflareFamily: "Cloudflare 家庭版"
        case .custom: "自定义"
        }
    }

    public var presetDescription: String {
        switch self {
        case .automatic: "使用当前网络提供的 DNS"
        case .loopback: "使用本机的 DNS 服务，例如 Clash"
        case .dns114, .ali, .dnsPod: "国内公共 DNS"
        case .cloudflare, .google: "通用公共 DNS"
        case .quad9: "拦截已知恶意域名"
        case .cloudflareFamily: "过滤恶意域名和成人内容"
        case .custom: "手动填写 IPv4 或 IPv6 地址"
        }
    }

    public func validatedManualServers() throws -> [String] {
        guard case .custom(let servers) = self else { return manualServers }
        guard !servers.isEmpty else { throw DNSConfigurationError.failure("请输入至少一个 DNS 地址。") }
        var seen = Set<String>()
        var validated: [String] = []
        for value in servers {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.contains("%"), !value.utf8.contains(0), let address = IPAddress(value) else {
                throw DNSConfigurationError.failure("请输入有效的 IPv4 或 IPv6 地址。")
            }
            if seen.insert(address.value).inserted { validated.append(address.value) }
        }
        return validated
    }
}

public enum DNSWriteStatus: Sendable, Equatable { case applied, cancelled, failed, savedButNotApplied, verificationFailed }
public struct DNSWriteResult: Sendable {
    public let status: DNSWriteStatus
    public let message: String
    public let snapshot: DNSConfigurationSnapshot?
    public init(status: DNSWriteStatus, message: String, snapshot: DNSConfigurationSnapshot? = nil) {
        self.status = status; self.message = message; self.snapshot = snapshot
    }
}

public protocol DNSConfigurationProviding: Sendable {
    func read() async throws -> DNSConfigurationSnapshot
    func write(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult
    func writePrimary(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult
    func writeCurrentAdapter(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult
    func writeSystem(serviceIDs: [String], action: DNSWriteAction) async -> DNSWriteResult
}

public extension DNSConfigurationProviding {
    /// Providers that only support explicit service writes cannot safely promise a guarded primary write.
    func writePrimary(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        DNSWriteResult(status: .failed, message: "当前配置服务无法验证主网络，无法执行快捷切换。")
    }

    func writeCurrentAdapter(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        DNSWriteResult(status: .failed, message: "当前配置服务无法验证网卡，无法写入 DNS。")
    }

    func writeSystem(serviceIDs: [String], action: DNSWriteAction) async -> DNSWriteResult {
        DNSWriteResult(status: .failed, message: "当前配置服务不支持批量写入 DNS。")
    }
}

/// The transaction boundary is replaceable; tests never instantiate a privileged session.
public protocol DNSPreferencesSession: AnyObject {
    func authorize() throws
    func lock() throws
    func configuration(serviceID: String) throws -> [String: Any]
    func setConfiguration(_ configuration: [String: Any], serviceID: String) throws
    func commit() throws
    func apply() throws
    func unlock()
}

public enum DNSConfigurationError: Error, LocalizedError, Sendable {
    case cancelled
    case primaryChanged
    case adapterChanged
    case systemServicesChanged
    case failure(String)
    public var errorDescription: String? {
        switch self {
        case .cancelled: "已取消授权，未修改 DNS。"
        case .primaryChanged: "主网络服务已变化，请重新打开 DNS 菜单。"
        case .adapterChanged: "当前网卡已变化，请重新选择 DNS。"
        case .systemServicesChanged: "当前网络位置的可配置服务已变化，请刷新后重试。"
        case .failure(let message): message
        }
    }
}

/// All potentially blocking system operations run away from the main actor.
public final class DNSConfigurationController: DNSConfigurationProviding, Sendable {
    private let makeSession: @Sendable () -> any DNSPreferencesSession
    private let readSnapshot: @Sendable () throws -> DNSConfigurationSnapshot
    private let readPrimaryServiceID: @Sendable () throws -> String?
    private let readCurrentAdapterServiceID: @Sendable () throws -> String?
    private let readSystemServiceIDs: @Sendable () throws -> Set<String>

    private enum Target: Sendable {
        case service(String), primary(String), adapter(String), system([String])

        var serviceIDs: [String] {
            switch self {
            case .service(let id), .primary(let id), .adapter(let id): [id]
            case .system(let ids): ids
            }
        }

        func changedAfterWrite(in snapshot: DNSConfigurationSnapshot) -> DNSConfigurationError? {
            switch self {
            case .primary(let id) where snapshot.primaryService?.id != id: .primaryChanged
            case .adapter(let id) where snapshot.currentAdapterService?.id != id: .adapterChanged
            case .system(let ids) where Set(snapshot.systemServices.map(\.id)) != Set(ids): .systemServicesChanged
            default: nil
            }
        }
    }

    public init(makeSession: @escaping @Sendable () -> any DNSPreferencesSession = { SystemDNSPreferencesSession() },
                readSnapshot: @escaping @Sendable () throws -> DNSConfigurationSnapshot = { try SystemDNSReader.read() },
                readPrimaryServiceID: @escaping @Sendable () throws -> String? = SystemDNSReader.currentPrimaryServiceID,
                readCurrentAdapterServiceID: @escaping @Sendable () throws -> String? = SystemDNSReader.currentAdapterServiceID,
                readSystemServiceIDs: @escaping @Sendable () throws -> Set<String> = SystemDNSReader.currentSystemServiceIDs) {
        self.makeSession = makeSession; self.readSnapshot = readSnapshot
        self.readPrimaryServiceID = readPrimaryServiceID
        self.readCurrentAdapterServiceID = readCurrentAdapterServiceID
        self.readSystemServiceIDs = readSystemServiceIDs
    }

    public func read() async throws -> DNSConfigurationSnapshot {
        try await Task.detached(priority: .userInitiated) { [readSnapshot] in try readSnapshot() }.value
    }

    public func write(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        await write(target: .service(serviceID), action: action)
    }

    public func writePrimary(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        await write(target: .primary(serviceID), action: action)
    }

    public func writeCurrentAdapter(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        await write(target: .adapter(serviceID), action: action)
    }

    public func writeSystem(serviceIDs: [String], action: DNSWriteAction) async -> DNSWriteResult {
        await write(target: .system(serviceIDs), action: action)
    }

    private func write(target: Target, action: DNSWriteAction) async -> DNSWriteResult {
        await Task.detached(priority: .userInitiated) {
            [makeSession, readSnapshot, readPrimaryServiceID, readCurrentAdapterServiceID, readSystemServiceIDs] in
            let expected: [String]
            do { expected = try action.validatedManualServers() }
            catch { return DNSWriteResult(status: .failed, message: error.localizedDescription) }

            let serviceIDs = target.serviceIDs
            let transaction = DNSWriteTransaction.perform(session: makeSession(), serviceIDs: serviceIDs, servers: expected) {
                switch target {
                case .primary(let id):
                    if try readPrimaryServiceID() != id { throw DNSConfigurationError.primaryChanged }
                case .adapter(let id):
                    if try readCurrentAdapterServiceID() != id { throw DNSConfigurationError.adapterChanged }
                case .system(let ids):
                    if try readSystemServiceIDs() != Set(ids) { throw DNSConfigurationError.systemServicesChanged }
                case .service:
                    break
                }
            }
            do {
                // Applying preferences notifies configd asynchronously. Allow a short propagation
                // interval, then report the actual readback rather than assuming a DNS server is active.
                if transaction.status == .applied { try await Task.sleep(for: .milliseconds(250)) }
                let snapshot = try readSnapshot()
                guard transaction.status == .applied else {
                    return DNSWriteResult(status: transaction.status, message: transaction.message, snapshot: snapshot)
                }
                let verified = snapshot.services.filter { serviceIDs.contains($0.id) && $0.manualServers == expected }
                guard verified.count == serviceIDs.count else {
                    return DNSWriteResult(status: .verificationFailed, message: "系统已接受保存和应用请求，但回读的手动 DNS 与目标不一致。请检查当前配置。", snapshot: snapshot)
                }
                let destination = if case .system = target {
                    "\(verified.count) 个网络服务"
                } else {
                    "「\(verified[0].name)」"
                }
                if let changed = target.changedAfterWrite(in: snapshot) {
                    return DNSWriteResult(status: .applied, message: "已更新\(destination)的 DNS。\(changed.localizedDescription)", snapshot: snapshot)
                }
                let current = snapshot.defaultDNSServers.joined(separator: "、")
                let message = expected.isEmpty ? "手动 DNS 地址已清空。" : "手动 DNS 已设为 \(expected.joined(separator: "、"))。"
                return DNSWriteResult(status: .applied,
                    message: message + "已核对\(destination)。" + (current.isEmpty ? "未读取到系统默认 DNS 地址。" : "系统默认 DNS：\(current)。"), snapshot: snapshot)
            } catch {
                let status: DNSWriteStatus = transaction.status == .applied ? .verificationFailed : transaction.status
                return DNSWriteResult(status: status, message: transaction.message + " 回读失败：\(error.localizedDescription)")
            }
        }.value
    }
}

enum DNSWriteTransaction {
    static func perform(session: any DNSPreferencesSession, serviceID: String, action: DNSWriteAction,
                        validateTarget: () throws -> Void = {}) -> DNSWriteResult {
        do {
            return try perform(session: session, serviceIDs: [serviceID], servers: action.validatedManualServers(),
                               validateTarget: validateTarget)
        } catch {
            return DNSWriteResult(status: .failed, message: error.localizedDescription)
        }
    }

    static func perform(session: any DNSPreferencesSession, serviceIDs: [String], servers: [String],
                        validateTarget: () throws -> Void) -> DNSWriteResult {
        guard !serviceIDs.isEmpty, serviceIDs.allSatisfy({ !$0.isEmpty }), Set(serviceIDs).count == serviceIDs.count else {
            return DNSWriteResult(status: .failed, message: "没有可配置的网络服务，请刷新后重试。")
        }
        var committed = false
        var locked = false
        defer { if locked { session.unlock() } }
        do {
            try validateTarget()
            try session.authorize()
            try session.lock(); locked = true
            try validateTarget()
            for serviceID in serviceIDs {
                var configuration = try session.configuration(serviceID: serviceID)
                if servers.isEmpty {
                    configuration.removeValue(forKey: kSCPropNetDNSServerAddresses as String)
                } else {
                    configuration[kSCPropNetDNSServerAddresses as String] = servers
                }
                try session.setConfiguration(configuration, serviceID: serviceID)
            }
            try validateTarget()
            try session.commit(); committed = true
            try session.apply()
            return DNSWriteResult(status: .applied, message: "手动 DNS 已保存，系统已接受应用请求。")
        } catch DNSConfigurationError.primaryChanged {
            return DNSWriteResult(status: .failed, message: DNSConfigurationError.primaryChanged.localizedDescription)
        } catch DNSConfigurationError.adapterChanged {
            return DNSWriteResult(status: .failed, message: DNSConfigurationError.adapterChanged.localizedDescription)
        } catch DNSConfigurationError.systemServicesChanged {
            return DNSWriteResult(status: .failed, message: DNSConfigurationError.systemServicesChanged.localizedDescription)
        } catch DNSConfigurationError.cancelled {
            return DNSWriteResult(status: committed ? .savedButNotApplied : .cancelled,
                message: committed ? "手动 DNS 已保存，但应用时取消了授权。持久配置可能已改变。" : "已取消授权，未修改 DNS。")
        } catch {
            return DNSWriteResult(status: committed ? .savedButNotApplied : .failed,
                message: committed ? "手动 DNS 已保存，但应用失败：\(error.localizedDescription)" : "未保存 DNS：\(error.localizedDescription)")
        }
    }
}

public enum SystemDNSReader {
    public static func read() throws -> DNSConfigurationSnapshot {
        guard let preferences = SCPreferencesCreate(nil, "NetWhisker" as CFString, nil) else { throw systemError("无法读取网络服务") }
        let currentServices = currentNetworkServices(in: preferences)
        let services = currentServices ?? (SCNetworkServiceCopyAll(preferences) as? [SCNetworkService]) ?? []
        let systemIDs = self.systemServiceIDs(in: currentServices ?? [])
        let state = try readNetworkState(includeInterfaces: true, includeServices: !systemIDs.isEmpty)
        let route = primaryRoute(in: state)
        let mainState = state.filter { !$0.key.hasPrefix("State:/Network/Service/") }
        let networkSignature = try JSONSerialization.data(withJSONObject: mainState, options: [.sortedKeys]).base64EncodedString()
        let infos = services.compactMap { service -> NetworkServiceInfo? in
            guard let id = SCNetworkServiceGetServiceID(service) as String? else { return nil }
            let networkInterface = SCNetworkServiceGetInterface(service)
            let interfaceName = networkInterface.flatMap { SCNetworkInterfaceGetBSDName($0) as String? } ?? "—"
            let config = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS)
                .flatMap { SCNetworkProtocolGetConfiguration($0) as? [String: Any] } ?? [:]
            return NetworkServiceInfo(id: id,
                name: SCNetworkServiceGetName(service) as String? ?? interfaceName,
                interfaceName: interfaceName, manualServers: config[kSCPropNetDNSServerAddresses as String] as? [String] ?? [],
                isEnabled: SCNetworkServiceGetEnabled(service))
        }.sorted {
            let firstIsPrimary = $0.id == route.serviceID
            let secondIsPrimary = $1.id == route.serviceID
            if firstIsPrimary != secondIsPrimary { return firstIsPrimary }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return try DNSConfigurationSnapshot(services: infos, resolvers: readResolvers(),
            networkSignature: networkSignature, primaryInterface: route.interface, primaryServiceID: route.serviceID,
            systemServiceIDs: systemIDs, currentAdapterServiceID: adapterServiceID(in: state, services: infos.filter { systemIDs.contains($0.id) }))
    }

    public static func currentPrimaryServiceID() throws -> String? {
        try primaryRoute(in: readNetworkState(includeInterfaces: false)).serviceID
    }

    public static func currentSystemServiceIDs() throws -> Set<String> {
        try systemServiceIDs(in: readCurrentServices())
    }

    public static func currentAdapterServiceID() throws -> String? {
        let services = try readCurrentServices()
        let eligible = systemServiceIDs(in: services)
        let infos = services.compactMap { service -> NetworkServiceInfo? in
            guard let id = SCNetworkServiceGetServiceID(service) as String?, eligible.contains(id),
                  let interface = SCNetworkServiceGetInterface(service),
                  let name = SCNetworkInterfaceGetBSDName(interface) as String? else { return nil }
            return NetworkServiceInfo(id: id, name: name, interfaceName: name)
        }
        return try adapterServiceID(in: readNetworkState(includeInterfaces: false, includeServices: true), services: infos)
    }

    private static func readCurrentServices() throws -> [SCNetworkService] {
        guard let preferences = SCPreferencesCreate(nil, "NetWhisker" as CFString, nil),
              let services = currentNetworkServices(in: preferences) else {
            throw systemError("无法读取当前网络位置")
        }
        return services
    }

    private static func currentNetworkServices(in preferences: SCPreferences) -> [SCNetworkService]? {
        guard let set = SCNetworkSetCopyCurrent(preferences) else { return nil }
        return SCNetworkSetCopyServices(set) as? [SCNetworkService]
    }

    private static func systemServiceIDs(in services: [SCNetworkService]) -> Set<String> {
        let adapterTypes = Set([kSCNetworkInterfaceTypeEthernet, kSCNetworkInterfaceTypeIEEE80211,
                                kSCNetworkInterfaceTypeBluetooth, kSCNetworkInterfaceTypeWWAN].map { $0 as String })
        return Set(services.compactMap { service in
            guard SCNetworkServiceGetEnabled(service),
                  let interface = SCNetworkServiceGetInterface(service),
                  let type = SCNetworkInterfaceGetInterfaceType(interface) as String?, adapterTypes.contains(type),
                  let name = SCNetworkInterfaceGetBSDName(interface) as String?, !name.isEmpty, !isTunnel(name),
                  let dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS),
                  SCNetworkProtocolGetEnabled(dns) else { return nil }
            return SCNetworkServiceGetServiceID(service) as String?
        })
    }

    static func adapterServiceID(in state: [String: Any], services: [NetworkServiceInfo]) -> String? {
        let families = ["IPv4", "IPv6"]
        let routes = families.compactMap { state["State:/Network/Global/" + $0] as? [String: Any] }.filter {
            $0["PrimaryInterface"] != nil || $0["PrimaryService"] != nil
        }
        guard !routes.isEmpty else { return nil }
        var direct = Set<String>()
        for route in routes {
            let interface = route["PrimaryInterface"] as? String
            if let id = route["PrimaryService"] as? String,
               services.contains(where: { $0.id == id && (interface == nil || $0.interfaceName == interface) }) {
                direct.insert(id)
            } else if interface.map(isTunnel) != true {
                // A distinct physical route without a known writable service is ambiguous.
                return nil
            }
        }
        if !direct.isEmpty { return direct.count == 1 ? direct.first : nil }

        // A VPN can mask the ordinary route. Use an active underlying adapter only
        // when the dynamic store reports a single eligible service for that link.
        let active = services.filter { service in
            families.contains { family in
                guard let properties = state["State:/Network/Service/\(service.id)/" + family] as? [String: Any] else { return false }
                return properties["InterfaceName"] as? String == service.interfaceName
                    && (properties["Addresses"] as? [String])?.isEmpty == false
            }
        }
        return active.count == 1 ? active.first?.id : nil
    }

    private static func isTunnel(_ interface: String) -> Bool {
        ["utun", "tun", "ipsec", "ppp", "gif", "stf"].contains(where: { interface.hasPrefix($0) })
    }

    static func primaryRoute(in values: [String: Any]) -> (interface: String?, serviceID: String?) {
        let families = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
        let routes = families.compactMap { values[$0] as? [String: Any] }.filter {
            $0["PrimaryInterface"] != nil || $0["PrimaryService"] != nil
        }
        func sharedValue(_ key: String) -> String? {
            guard let first = routes.first?[key] as? String, !first.isEmpty,
                  routes.allSatisfy({ $0[key] as? String == first }) else { return nil }
            return first
        }
        return (sharedValue("PrimaryInterface"), sharedValue("PrimaryService"))
    }

    private static func readNetworkState(includeInterfaces: Bool, includeServices: Bool = false) throws -> [String: Any] {
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
        var patterns = includeInterfaces ? ["State:/Network/Interface/[^/]+/(IPv4|IPv6)"] : []
        if includeServices { patterns.append("State:/Network/Service/[^/]+/(IPv4|IPv6)") }
        guard let store = SCDynamicStoreCreate(nil, "NetWhisker snapshot" as CFString, nil, nil),
              let values = SCDynamicStoreCopyMultiple(store, keys as CFArray, patterns as CFArray) as? [String: Any] else {
            throw systemError("无法读取当前网络状态")
        }
        return values
    }

    static func readResolvers() throws -> [DNSResolver] {
        DNSConfigurationParser.parse(try LocalNetworkReport.resolvers.read())
    }
}

public final class SystemDNSPreferencesSession: DNSPreferencesSession {
    private var authorization: AuthorizationRef?
    private var preferences: SCPreferences?
    public init() {}
    deinit { if let authorization { AuthorizationFree(authorization, []) } }

    public func authorize() throws {
        var reference: AuthorizationRef?
        let created = AuthorizationCreate(nil, nil, [], &reference)
        guard created == errAuthorizationSuccess, let reference else { throw authorizationError(created) }
        authorization = reference
        // Explicit rights acquisition makes user cancellation distinguishable from a later commit failure.
        // configd's SCPreferences authorization right (not the System Settings pane's right).
        let status = "system.services.systemconfiguration.network".withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(reference, &rights, nil, [.interactionAllowed, .extendRights, .preAuthorize], nil)
            }
        }
        guard status == errAuthorizationSuccess else { throw authorizationError(status) }
        guard let preferences = SCPreferencesCreateWithAuthorization(nil, "NetWhisker" as CFString, nil, reference) else {
            throw systemError("无法创建网络配置会话")
        }
        self.preferences = preferences
    }

    public func lock() throws {
        guard let preferences, SCPreferencesLock(preferences, false) else { throw systemError("网络配置正在使用中或无法锁定") }
    }
    public func configuration(serviceID: String) throws -> [String: Any] {
        let service = try service(serviceID)
        guard let dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS) else { return [:] }
        return SCNetworkProtocolGetConfiguration(dns) as? [String: Any] ?? [:]
    }
    public func setConfiguration(_ configuration: [String: Any], serviceID: String) throws {
        let service = try service(serviceID)
        var dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS)
        if dns == nil {
            if configuration.isEmpty { return }
            guard SCNetworkServiceAddProtocolType(service, kSCNetworkProtocolTypeDNS) else { throw systemError("此网络服务无法配置 DNS") }
            dns = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeDNS)
        }
        guard let dns, SCNetworkProtocolSetConfiguration(dns, configuration as CFDictionary) else { throw systemError("无法更新 DNS 地址") }
    }
    public func commit() throws {
        guard let preferences, SCPreferencesCommitChanges(preferences) else { throw systemError("保存网络配置失败") }
    }
    public func apply() throws {
        guard let preferences, SCPreferencesApplyChanges(preferences) else { throw systemError("应用网络配置失败") }
    }
    public func unlock() { if let preferences { SCPreferencesUnlock(preferences) } }
    private func service(_ id: String) throws -> SCNetworkService {
        guard let preferences, let service = SCNetworkServiceCopy(preferences, id as CFString) else {
            throw DNSConfigurationError.failure("选定的网络服务已不存在，请重新选择。")
        }
        return service
    }
}

private func authorizationError(_ code: OSStatus) -> DNSConfigurationError {
    code == errAuthorizationCanceled ? .cancelled : .failure("系统授权失败（\(code)）。")
}
private func systemError(_ prefix: String) -> DNSConfigurationError {
    let code = SCError()
    let detail = String(cString: SCErrorString(code))
    return .failure("\(prefix)：\(detail)（\(code)）。")
}
