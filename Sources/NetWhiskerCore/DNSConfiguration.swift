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

    public init(id: String, section: String = "默认", domain: String? = nil, interfaceName: String? = nil,
                nameservers: [String] = [], searchDomains: [String] = [], flags: String = "", options: String? = nil, order: Int? = nil) {
        self.id = id; self.section = section; self.domain = domain; self.interfaceName = interfaceName
        self.nameservers = nameservers; self.searchDomains = searchDomains; self.flags = flags
        self.options = options; self.order = order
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

    public init(services: [NetworkServiceInfo], resolvers: [DNSResolver], readAt: Date = Date(), networkSignature: String = "", primaryInterface: String? = nil) {
        self.services = services; self.resolvers = resolvers; self.readAt = readAt
        self.networkSignature = networkSignature
        self.primaryInterface = primaryInterface
    }

    /// Excludes the read time, so opening the panel does not invalidate existing results.
    public var fingerprint: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let serviceData = (try? encoder.encode(services.sorted { $0.id < $1.id })) ?? Data()
        let resolverData = (try? encoder.encode(resolvers)) ?? Data()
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
        var domain: String?
        var interface: String?
        var servers: [String] = []
        var search: [String] = []
        var flags = ""
        var options: String?
        var order: Int?
        func flush() {
            guard let number else { return }
            resolvers.append(DNSResolver(id: "\(section)-\(number)", section: section, domain: domain,
                interfaceName: interface, nameservers: servers, searchDomains: search,
                flags: flags, options: options, order: order))
        }
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("DNS configuration") {
                flush(); number = nil
                section = line.contains("scoped") ? "按接口" : line.contains("service-specific") ? "按服务" : "默认"
            } else if line.hasPrefix("resolver #") {
                flush()
                number = String(line.dropFirst("resolver #".count))
                domain = nil; interface = nil; servers = []; search = []; flags = ""; options = nil; order = nil
            } else if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key.hasPrefix("nameserver[") { servers.append(value) }
                else if key.hasPrefix("search domain[") { search.append(value) }
                else if key == "domain" { domain = value }
                else if key == "flags" { flags = value }
                else if key == "options" { options = value }
                else if key == "order" { order = Int(value) }
                else if key == "if_index", let begin = value.firstIndex(of: "("), let end = value.lastIndex(of: ")") {
                    interface = String(value[value.index(after: begin)..<end])
                }
            }
        }
        flush()
        return resolvers
    }
}

public enum DNSWriteAction: Sendable, Equatable { case loopback, automatic }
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
    case failure(String)
    public var errorDescription: String? {
        switch self {
        case .cancelled: "已取消授权，未修改 DNS。"
        case .failure(let message): message
        }
    }
}

/// All potentially blocking system operations run away from the main actor.
public final class DNSConfigurationController: DNSConfigurationProviding, Sendable {
    private let makeSession: @Sendable () -> any DNSPreferencesSession
    private let readSnapshot: @Sendable () throws -> DNSConfigurationSnapshot

    public init(makeSession: @escaping @Sendable () -> any DNSPreferencesSession = { SystemDNSPreferencesSession() },
                readSnapshot: @escaping @Sendable () throws -> DNSConfigurationSnapshot = { try SystemDNSReader.read() }) {
        self.makeSession = makeSession; self.readSnapshot = readSnapshot
    }

    public func read() async throws -> DNSConfigurationSnapshot {
        try await Task.detached(priority: .userInitiated) { [readSnapshot] in try readSnapshot() }.value
    }

    public func write(serviceID: String, action: DNSWriteAction) async -> DNSWriteResult {
        await Task.detached(priority: .userInitiated) { [makeSession, readSnapshot] in
            let transaction = DNSWriteTransaction.perform(session: makeSession(), serviceID: serviceID, action: action)
            do {
                // Applying preferences notifies configd asynchronously. Allow a short propagation
                // interval, then report the actual readback rather than assuming a DNS server is active.
                if transaction.status == .applied { try await Task.sleep(for: .milliseconds(250)) }
                let snapshot = try readSnapshot()
                guard transaction.status == .applied else {
                    return DNSWriteResult(status: transaction.status, message: transaction.message, snapshot: snapshot)
                }
                let expected = action == .loopback ? ["127.0.0.1"] : []
                guard let service = snapshot.services.first(where: { $0.id == serviceID }), service.manualServers == expected else {
                    return DNSWriteResult(status: .verificationFailed, message: "系统已接受保存和应用请求，但回读的手动 DNS 与目标不一致。请检查当前配置。", snapshot: snapshot)
                }
                let current = snapshot.configuredServers.joined(separator: "、")
                let message = action == .loopback ? "手动 DNS 已设为 127.0.0.1。" : "手动 DNS 地址已清空，搜索域等其他字段已保留。"
                return DNSWriteResult(status: .applied,
                    message: message + "系统已接受应用请求。" + (current.isEmpty ? "当前未读取到生效 DNS 服务器。" : "当前 DNS 配置入口：\(current)。"), snapshot: snapshot)
            } catch {
                let status: DNSWriteStatus = transaction.status == .applied ? .verificationFailed : transaction.status
                return DNSWriteResult(status: status, message: transaction.message + " 回读失败：\(error.localizedDescription)")
            }
        }.value
    }
}

enum DNSWriteTransaction {
    static func perform(session: any DNSPreferencesSession, serviceID: String, action: DNSWriteAction) -> DNSWriteResult {
        var committed = false
        var locked = false
        defer { if locked { session.unlock() } }
        do {
            try session.authorize()
            try session.lock(); locked = true
            var configuration = try session.configuration(serviceID: serviceID)
            if action == .loopback { configuration[kSCPropNetDNSServerAddresses as String] = ["127.0.0.1"] }
            else { configuration.removeValue(forKey: kSCPropNetDNSServerAddresses as String) }
            try session.setConfiguration(configuration, serviceID: serviceID)
            try session.commit(); committed = true
            try session.apply()
            return DNSWriteResult(status: .applied, message: "手动 DNS 已保存，系统已接受应用请求。")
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
        let networkState = try readNetworkState()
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
            let firstIsPrimary = $0.interfaceName == networkState.primaryInterface
            let secondIsPrimary = $1.interfaceName == networkState.primaryInterface
            if firstIsPrimary != secondIsPrimary { return firstIsPrimary }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let text = try readSCUtil()
        return DNSConfigurationSnapshot(services: infos, resolvers: DNSConfigurationParser.parse(text),
            networkSignature: networkState.signature, primaryInterface: networkState.primaryInterface)
    }

    private static func readNetworkState() throws -> (signature: String, primaryInterface: String?) {
        guard let store = SCDynamicStoreCreate(nil, "NetWhisker snapshot" as CFString, nil, nil),
              let values = SCDynamicStoreCopyMultiple(store,
                  ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] as CFArray,
                  ["State:/Network/Interface/[^/]+/(IPv4|IPv6)"] as CFArray) as? [String: Any] else {
            throw systemError("无法读取当前网络状态")
        }
        let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        let ipv4 = values["State:/Network/Global/IPv4"] as? [String: Any]
        let ipv6 = values["State:/Network/Global/IPv6"] as? [String: Any]
        let primaryInterface = ipv4?["PrimaryInterface"] as? String ?? ipv6?["PrimaryInterface"] as? String
        return (data.base64EncodedString(), primaryInterface)
    }

    private static func readSCUtil() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
        process.arguments = ["--dns"]
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit(); timeout.cancel()
        guard process.terminationStatus == 0 else { throw DNSConfigurationError.failure("读取系统 DNS 失败或超时（\(process.terminationStatus)）。") }
        return String(decoding: data, as: UTF8.self)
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
