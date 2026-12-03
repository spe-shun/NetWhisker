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

    public init(services: [NetworkServiceInfo], resolvers: [DNSResolver], readAt: Date = Date(), networkSignature: String = "", primaryInterface: String? = nil, primaryServiceID: String? = nil) {
        self.services = services; self.resolvers = resolvers; self.readAt = readAt
        self.networkSignature = networkSignature
        self.primaryInterface = primaryInterface
        self.primaryServiceID = primaryServiceID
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

public enum DNSWriteAction: CaseIterable, Sendable, Equatable {
    case automatic, loopback, dns114

    public var manualServers: [String] {
        switch self {
        case .automatic: []
        case .loopback: ["127.0.0.1"]
        case .dns114: ["114.114.114.114"]
        }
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
}

public extension DNSConfigurationProviding {
    /// Providers that only support explicit service writes cannot safely promise a guarded primary write.
    func writePrimary(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        DNSWriteResult(status: .failed, message: "当前配置服务无法验证主网络，无法执行快捷切换。")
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
    case failure(String)
    public var errorDescription: String? {
        switch self {
        case .cancelled: "已取消授权，未修改 DNS。"
        case .primaryChanged: "主网络服务已变化，请重新打开 DNS 菜单。"
        case .failure(let message): message
        }
    }
}

/// All potentially blocking system operations run away from the main actor.
public final class DNSConfigurationController: DNSConfigurationProviding, Sendable {
    private let makeSession: @Sendable () -> any DNSPreferencesSession
    private let readSnapshot: @Sendable () throws -> DNSConfigurationSnapshot
    private let readPrimaryServiceID: @Sendable () throws -> String?

    public init(makeSession: @escaping @Sendable () -> any DNSPreferencesSession = { SystemDNSPreferencesSession() },
                readSnapshot: @escaping @Sendable () throws -> DNSConfigurationSnapshot = { try SystemDNSReader.read() },
                readPrimaryServiceID: @escaping @Sendable () throws -> String? = SystemDNSReader.currentPrimaryServiceID) {
        self.makeSession = makeSession; self.readSnapshot = readSnapshot
        self.readPrimaryServiceID = readPrimaryServiceID
    }

    public func read() async throws -> DNSConfigurationSnapshot {
        try await Task.detached(priority: .userInitiated) { [readSnapshot] in try readSnapshot() }.value
    }

    public func write(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        await write(serviceID: serviceID, action: action, requirePrimary: false)
    }

    public func writePrimary(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        await write(serviceID: serviceID, action: action, requirePrimary: true)
    }

    private func write(serviceID: String, action: DNSWriteAction, requirePrimary: Bool) async -> DNSWriteResult {
        await Task.detached(priority: .userInitiated) { [makeSession, readSnapshot, readPrimaryServiceID] in
            let transaction = DNSWriteTransaction.perform(session: makeSession(), serviceID: serviceID, action: action) {
                if requirePrimary, try readPrimaryServiceID() != serviceID { throw DNSConfigurationError.primaryChanged }
            }
            do {
                // Applying preferences notifies configd asynchronously. Allow a short propagation
                // interval, then report the actual readback rather than assuming a DNS server is active.
                if transaction.status == .applied { try await Task.sleep(for: .milliseconds(250)) }
                let snapshot = try readSnapshot()
                guard transaction.status == .applied else {
                    return DNSWriteResult(status: transaction.status, message: transaction.message, snapshot: snapshot)
                }
                let expected = action.manualServers
                guard let service = snapshot.services.first(where: { $0.id == serviceID }), service.manualServers == expected else {
                    return DNSWriteResult(status: .verificationFailed, message: "系统已接受保存和应用请求，但回读的手动 DNS 与目标不一致。请检查当前配置。", snapshot: snapshot)
                }
                if requirePrimary, snapshot.primaryService?.id != serviceID {
                    return DNSWriteResult(status: .applied,
                        message: "DNS 已保存至「\(service.name)」。当前主网络服务已变化，请重新打开 DNS 菜单。", snapshot: snapshot)
                }
                let current = snapshot.defaultDNSServers.joined(separator: "、")
                let message = expected.isEmpty ? "手动 DNS 地址已清空。" : "手动 DNS 已设为 \(expected.joined(separator: "、"))。"
                return DNSWriteResult(status: .applied,
                    message: message + "系统已接受应用请求。" + (current.isEmpty ? "未读取到系统默认 DNS 地址。" : "系统默认 DNS：\(current)。"), snapshot: snapshot)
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
        var committed = false
        var locked = false
        defer { if locked { session.unlock() } }
        do {
            try validateTarget()
            try session.authorize()
            try session.lock(); locked = true
            try validateTarget()
            var configuration = try session.configuration(serviceID: serviceID)
            let servers = action.manualServers
            if servers.isEmpty {
                configuration.removeValue(forKey: kSCPropNetDNSServerAddresses as String)
            } else {
                configuration[kSCPropNetDNSServerAddresses as String] = servers
            }
            try session.setConfiguration(configuration, serviceID: serviceID)
            try validateTarget()
            try session.commit(); committed = true
            try session.apply()
            return DNSWriteResult(status: .applied, message: "手动 DNS 已保存，系统已接受应用请求。")
        } catch DNSConfigurationError.primaryChanged {
            return DNSWriteResult(status: .failed, message: DNSConfigurationError.primaryChanged.localizedDescription)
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
        let services: [SCNetworkService]
        if let set = SCNetworkSetCopyCurrent(preferences) {
            services = (SCNetworkSetCopyServices(set) as? [SCNetworkService]) ?? []
        } else {
            services = (SCNetworkServiceCopyAll(preferences) as? [SCNetworkService]) ?? []
        }
        let state = try readNetworkState(includeInterfaces: true)
        let route = primaryRoute(in: state)
        let networkSignature = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).base64EncodedString()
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
            networkSignature: networkSignature, primaryInterface: route.interface, primaryServiceID: route.serviceID)
    }

    public static func currentPrimaryServiceID() throws -> String? {
        try primaryRoute(in: readNetworkState(includeInterfaces: false)).serviceID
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

    private static func readNetworkState(includeInterfaces: Bool) throws -> [String: Any] {
        let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
        let patterns = includeInterfaces ? ["State:/Network/Interface/[^/]+/(IPv4|IPv6)"] : []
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
