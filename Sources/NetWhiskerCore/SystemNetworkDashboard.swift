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
}

struct TrafficCounters: Equatable {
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
        var carrierSignature: [String] = []
        for id in candidates where interface != nil {
            let device = values["Setup:/Network/Service/\(id)/Interface"]
            guard let name = device?["DeviceName"] as? String, name.hasPrefix("en"),
                  let hardware = device?["Hardware"] as? String, ["AirPort", "Ethernet", "Wi-Fi"].contains(hardware) else { continue }
            let states = ["IPv4", "IPv6"].compactMap { values["State:/Network/Service/\(id)/" + $0] }
            guard states.contains(where: { $0["InterfaceName"] as? String == name && !($0["Addresses"] as? [String] ?? []).isEmpty }) else { continue }
            carrier = name
            carrierSignature = [id, name] + states.flatMap { ($0["Addresses"] as? [String] ?? []) +
                [$0["Router"], $0["NetworkSignature"]].compactMap { $0 as? String } }
            break
        }
        let signature = [service, interface, service4["NetworkSignature"] as? String, service6["NetworkSignature"] as? String]
            .compactMap { $0 } + carrierSignature
        return DashboardNetworkPath(environment: env, trafficInterface: carrier, identity: signature)
    }

    private static func unique(_ strings: [String]) -> [String] {
        var seen = Set<String>()
        return strings.filter { seen.insert($0).inserted }
    }

    static func counters(interface: String) -> TrafficCounters? {
        let index = if_nametoindex(interface)
        guard index != 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(bitPattern: index)]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        return bytes.withUnsafeMutableBytes { raw -> TrafficCounters? in
            guard sysctl(&mib, 6, raw.baseAddress, &length, nil, 0) == 0 else { return nil }
            var offset = 0
            while offset + 4 <= length {
                let size = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size >= 4, size <= length - offset else { break }
                if raw[offset + 3] == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if message.ifm_index == index {
                        return TrafficCounters(received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes,
                                               uptime: ProcessInfo.processInfo.systemUptime)
                    }
                }
                offset += size
            }
            return nil
        }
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
