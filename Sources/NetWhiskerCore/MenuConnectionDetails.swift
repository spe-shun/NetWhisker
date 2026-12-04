import CoreWLAN
import Darwin
import Foundation
import Network
import SystemConfiguration

public struct MenuConnectionDetails: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case wifi, ethernet, cellular, hotspot, other
    }

    public let interfaceName: String
    public let kind: Kind
    public let serviceName: String?
    public let linkMegabitsPerSecond: Double?
    public let ipv4: [String]
    public let ipv6: [String]
    public let isExpensive: Bool

    public init(interfaceName: String, kind: Kind, serviceName: String?, linkMegabitsPerSecond: Double?,
                ipv4: [String], ipv6: [String], isExpensive: Bool) {
        self.interfaceName = interfaceName
        self.kind = kind
        self.serviceName = serviceName
        self.linkMegabitsPerSecond = linkMegabitsPerSecond
        self.ipv4 = ipv4
        self.ipv6 = ipv6
        self.isExpensive = isExpensive
    }

    @concurrent public static func read(interface: String, serviceName: String?, hardware: String?,
                                        interfaceType: NWInterface.InterfaceType?, isExpensive: Bool) async -> Self {
        let detected = Self.kind(hardware: hardware, interfaceType: interfaceType)
        let configured = detected == .wifi || detected == .cellular || detected == .hotspot
            ? nil : configuredInterface(named: interface)
        let systemType = configured.flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
        let systemName = configured.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? }
        let kind = Self.kind(hardware: hardware, interfaceType: interfaceType, systemType: systemType, systemName: systemName)
        let addresses = readAddresses(of: interface)
        let rate: Double?
        switch kind {
        case .wifi:
            let transmitRate = CWWiFiClient.shared().interface(withName: interface)?.transmitRate()
            rate = transmitRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        case .ethernet:
            rate = configured.flatMap(activeEthernetRate)
        case .cellular, .hotspot, .other:
            rate = nil
        }
        return Self(interfaceName: interface, kind: kind, serviceName: serviceName, linkMegabitsPerSecond: rate,
                    ipv4: addresses.ipv4, ipv6: addresses.ipv6, isExpensive: isExpensive)
    }

    static func kind(hardware: String?, interfaceType: NWInterface.InterfaceType?, systemType: String? = nil,
                     systemName: String? = nil) -> Kind {
        let hardware = hardware?.lowercased()
        let systemName = systemName?.lowercased()
        if let systemName, (systemName.hasPrefix("iphone") || systemName.hasPrefix("ipad")), systemName.contains("usb") {
            return .hotspot
        }
        if interfaceType == .wifi || ["airport", "wi-fi", "ieee80211"].contains(hardware ?? "")
            || systemType == kSCNetworkInterfaceTypeIEEE80211 as String {
            return .wifi
        }
        if interfaceType == .cellular || systemType == kSCNetworkInterfaceTypeWWAN as String {
            return .cellular
        }
        if interfaceType == .wiredEthernet || hardware == "ethernet" || systemType == kSCNetworkInterfaceTypeEthernet as String {
            return .ethernet
        }
        return .other
    }

    private static func configuredInterface(named name: String) -> SCNetworkInterface? {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return interfaces.first { SCNetworkInterfaceGetBSDName($0) as String? == name }
    }

    private static func activeEthernetRate(_ interface: SCNetworkInterface) -> Double? {
        var active: Unmanaged<CFDictionary>?
        let success = SCNetworkInterfaceCopyMediaOptions(interface, nil, &active, nil, true)
        let description = active?.takeRetainedValue() as? [String: Any]
        guard success, let subtype = description?[kSCPropNetEthernetMediaSubType as String] as? String else { return nil }
        return ethernetRate(for: subtype)
    }

    static func ethernetRate(for subtype: String) -> Double? {
        let subtype = subtype.lowercased()
        let number = subtype.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        guard let rate = Double(number), rate.isFinite, rate > 0 else { return nil }
        let media = subtype.dropFirst(number.count)
        if media.hasPrefix("base") || media.hasPrefix("m-") { return rate }
        if media.hasPrefix("gbase") || media.hasPrefix("g-") { return rate * 1_000 }
        return nil
    }

    private static func readAddresses(of interface: String) -> (ipv4: [String], ipv6: [String]) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return ([], []) }
        defer { freeifaddrs(head) }
        var ipv4: [String] = []
        var ipv6: [String] = []
        for pointer in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let name = entry.ifa_name, String(cString: name) == interface, let address = entry.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6,
                  let cidr = EnvironmentInterfaces.numericAddress(address, mask: entry.ifa_netmask) else { continue }
            if family == AF_INET { ipv4.append(cidr) }
            else { ipv6.append(cidr) }
        }
        return (preferredAddresses(ipv4, family: AF_INET), preferredAddresses(ipv6, family: AF_INET6))
    }

    static func preferredAddresses(_ addresses: [String], family: Int32) -> [String] {
        var seen: Set<String> = []
        var usable: [String] = []
        var privateV6: [String] = []
        var linkLocal: [String] = []
        for address in addresses where seen.insert(address).inserted {
            let text = address.lowercased()
            if family == AF_INET6 {
                if ["fe8", "fe9", "fea", "feb"].contains(text.prefix(3)) || text.contains("%") {
                    linkLocal.append(address)
                } else if text.hasPrefix("fc") || text.hasPrefix("fd") {
                    privateV6.append(address)
                } else {
                    usable.append(address)
                }
            } else if text.hasPrefix("169.254.") {
                linkLocal.append(address)
            } else {
                usable.append(address)
            }
        }
        return usable + privateV6 + linkLocal
    }
}
