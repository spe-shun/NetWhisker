import Darwin
import Foundation
import SystemConfiguration

public struct NetworkEnvironmentSnapshot: Equatable, Sendable {
    public let interfaceName: String?
    public let serviceName: String?
    public let addresses: [String]
    public let gateways: [String]
    public let dnsServers: [String]
}

struct DashboardNetworkPath: Equatable {
    let environment: NetworkEnvironmentSnapshot
    let trafficInterface: String?
    // The local network signature can distinguish networks that reuse the same IP range.
    let identity: [String]
    let menuConnection: MenuConnectionTarget?

    init(environment: NetworkEnvironmentSnapshot, trafficInterface: String?, identity: [String],
         menuConnection: MenuConnectionTarget? = nil) {
        self.environment = environment
        self.trafficInterface = trafficInterface
        self.identity = identity
        self.menuConnection = menuConnection
    }
}

struct MenuConnectionTarget: Equatable, Sendable {
    let interfaceName: String
    let serviceName: String?
    let hardware: String?
}

struct TrafficCounters: Equatable {
    let interfaceIndex: UInt32
    let received: UInt64
    let sent: UInt64
    let uptime: TimeInterval
}

enum SystemNetworkDashboard {
    static func readPath(includeEnvironment: Bool) -> DashboardNetworkPath {
        var keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6", "Setup:/Network/Global/IPv4"]
        if includeEnvironment { keys.append("State:/Network/Global/DNS") }
        let serviceState = includeEnvironment ? "(IPv4|IPv6|DNS)" : "(IPv4|IPv6)"
        let patterns = ["State:/Network/Service/[^/]+/" + serviceState,
                        "Setup:/Network/Service/[^/]+(/Interface)?",
                        "State:/Network/Interface/[^/]+/(IPv4|IPv6)"]
        let values = SCDynamicStoreCopyMultiple(nil, keys as CFArray, patterns as CFArray) as? [String: [String: Any]]
        return path(from: values ?? [:])
    }

    static func path(from values: [String: [String: Any]]) -> DashboardNetworkPath {
        let v4 = values["State:/Network/Global/IPv4"] ?? [:]
        let v6 = values["State:/Network/Global/IPv6"] ?? [:]
        let primary = v4["PrimaryInterface"] as? String != nil ? v4 : v6
        let interface = primary["PrimaryInterface"] as? String
        let service = primary["PrimaryService"] as? String
        let setup = service.flatMap { values["Setup:/Network/Service/" + $0] }
        func state(_ family: String) -> [String: Any] {
            if let service, let properties = values["State:/Network/Service/\(service)/\(family)"] { return properties }
            if let interface, let properties = values["State:/Network/Interface/\(interface)/\(family)"] { return properties }
            return [:]
        }
        let service4 = state("IPv4")
        let service6 = state("IPv6")
        let addresses = (service4["Addresses"] as? [String] ?? []) + (service6["Addresses"] as? [String] ?? [])
        let gateways = [service4["Router"], service6["Router"], v4["Router"], v6["Router"]].compactMap { $0 as? String }
        let dns = values["State:/Network/Global/DNS"]?["ServerAddresses"] as? [String]
            ?? state("DNS")["ServerAddresses"] as? [String] ?? []
        let env = NetworkEnvironmentSnapshot(interfaceName: interface, serviceName: setup?["UserDefinedName"] as? String,
                                             addresses: addresses, gateways: unique(gateways), dnsServers: unique(dns))

        // A default VPN route may mask the actual Ethernet or Wi-Fi carrier. Pick just
        // one active configured hardware service, in the system's service preference order.
        let order = values["Setup:/Network/Global/IPv4"]?["ServiceOrder"] as? [String] ?? []
        let candidates = [service].compactMap { $0 } + order
        var carrier: String?
        var carrierService: String?
        var carrierSignature: [String] = []
        for id in candidates where interface != nil {
            let device = values["Setup:/Network/Service/\(id)/Interface"]
            guard let name = device?["DeviceName"] as? String, name.hasPrefix("en"),
                  let hardware = device?["Hardware"] as? String, ["AirPort", "Ethernet", "Wi-Fi"].contains(hardware) else { continue }
            let states = ["IPv4", "IPv6"].compactMap { values["State:/Network/Service/\(id)/" + $0] }
            guard states.contains(where: { $0["InterfaceName"] as? String == name && !($0["Addresses"] as? [String] ?? []).isEmpty }) else { continue }
            carrier = name
            carrierService = id
            carrierSignature = [id, name] + states.flatMap { ($0["Addresses"] as? [String] ?? []) +
                [$0["Router"], $0["NetworkSignature"]].compactMap { $0 as? String } }
            break
        }
        let signature = [service, interface, service4["NetworkSignature"] as? String, service6["NetworkSignature"] as? String]
            .compactMap { $0 } + carrierSignature
        let connectionService = carrierService ?? service
        let connectionConfig = connectionService.flatMap { values["Setup:/Network/Service/" + $0] }
        let connectionDevice = connectionService.flatMap { values["Setup:/Network/Service/" + $0 + "/Interface"] }
        let connection = (carrier ?? interface).map { name in
            MenuConnectionTarget(interfaceName: name,
                                 serviceName: connectionConfig?["UserDefinedName"] as? String,
                                 hardware: connectionDevice?["Hardware"] as? String)
        }
        return DashboardNetworkPath(environment: env, trafficInterface: carrier, identity: signature, menuConnection: connection)
    }

    private static func unique(_ strings: [String]) -> [String] {
        var seen = Set<String>()
        return strings.filter { seen.insert($0).inserted }
    }
}

// Owned by one dashboard. The index is stable while that interface stays attached.
@MainActor
final class InterfaceTrafficReader {
    private let indexForName: (String) -> UInt32
    private let readData: (UInt32) -> ifmibdata?
    private var cachedInterface: (name: String, index: UInt32)?

    init(indexForName: @escaping (String) -> UInt32 = { if_nametoindex($0) },
         readData: @escaping (UInt32) -> ifmibdata? = InterfaceTrafficReader.interfaceData) {
        self.indexForName = indexForName
        self.readData = readData
    }

    func counters(interface: String) -> TrafficCounters? {
        if let cachedInterface, cachedInterface.name == interface,
           let sample = sample(interface: interface, index: cachedInterface.index) {
            return sample
        }
        cachedInterface = nil
        let index = indexForName(interface)
        guard index != 0, let sample = sample(interface: interface, index: index) else { return nil }
        cachedInterface = (interface, index)
        return sample
    }

    private func sample(interface: String, index: UInt32) -> TrafficCounters? {
        guard var record = readData(index),
              withUnsafeBytes(of: &record.ifmd_name, { $0.prefix { $0 != 0 }.elementsEqual(interface.utf8) }) else {
            return nil
        }
        return TrafficCounters(interfaceIndex: index, received: record.ifmd_data.ifi_ibytes,
                               sent: record.ifmd_data.ifi_obytes, uptime: ProcessInfo.processInfo.systemUptime)
    }

    // IFDATA_GENERAL exports the 64-bit counters. NET_RT_IFLIST2 rounds and narrows
    // the same fields for non-platform binaries on macOS 26.
    nonisolated static func interfaceData(index: UInt32) -> ifmibdata? {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(bitPattern: index), IFDATA_GENERAL]
        var record = ifmibdata()
        var length = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &record, &length, nil, 0) == 0,
              length == MemoryLayout<ifmibdata>.size else { return nil }
        return record
    }
}

private final class QualityRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum HTTPQualityProbe {
    static func check(_ url: URL, timeoutSeconds: Int) async throws -> Bool {
        try await check(url, timeoutSeconds: timeoutSeconds, configuration: .ephemeral)
    }

    static func check(_ url: URL, timeoutSeconds: Int = 8, configuration config: URLSessionConfiguration) async throws -> Bool {
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = TimeInterval(timeoutSeconds)
        config.timeoutIntervalForResource = TimeInterval(timeoutSeconds)
        let session = URLSession(configuration: config, delegate: QualityRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "HEAD"
        request.timeoutInterval = TimeInterval(timeoutSeconds)
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
    }
}
