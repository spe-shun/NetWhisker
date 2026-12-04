import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

public enum EnvironmentInterfaces {
    public static func read() throws -> [EnvironmentGroup] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: String(format: NSLocalizedString("无法读取网络接口（%1$@，errno %2$@）", comment: ""), "\(String(cString: strerror(code)))", "\(code)")
            ])
        }
        guard let head else { return [] }
        defer { freeifaddrs(head) }

        var interfaces: [String: Interface] = [:]
        for pointer in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let cName = entry.ifa_name, let address = entry.ifa_addr else { continue }
            let name = String(cString: cName)
            interfaces[name, default: Interface(name: name, flags: entry.ifa_flags)].add(entry, address: address)
        }

        let wireless = CWWiFiClient.shared().interfaces() ?? []
        let links = SCDynamicStoreCopyMultiple(nil, nil, ["State:/Network/Interface/[^/]+/Link"] as CFArray)
            as? [String: [String: Any]]
        return interfaces.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { interface in
            let link = links?["State:/Network/Interface/\(interface.name)/Link"]?["Active"] as? Bool
            let wifi = wireless.first { $0.interfaceName == interface.name }
            return interface.group(wifi: wifi, link: link)
        }
    }

    // Darwin may omit trailing zero octets from the sockaddr used for a netmask.
    static func prefixLength(mask: UnsafePointer<sockaddr>, family: Int32) -> Int? {
        let offset: Int?
        let count: Int
        switch family {
        case AF_INET:
            offset = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr)
            count = MemoryLayout<in_addr>.size
        case AF_INET6:
            offset = MemoryLayout<sockaddr_in6>.offset(of: \.sin6_addr)
            count = MemoryLayout<in6_addr>.size
        default:
            return nil
        }
        guard let offset else { return nil }
        let bytes = UnsafeRawBufferPointer(start: mask, count: Int(mask.pointee.sa_len))
        let octets = bytes.dropFirst(offset).prefix(count)
        var prefix = 0
        var foundZero = false
        for octet in octets {
            for shift in (0..<8).reversed() {
                if octet & (1 << shift) == 0 { foundZero = true }
                else if foundZero { return nil }
                else { prefix += 1 }
            }
        }
        return prefix
    }

    private static func numericHost(_ address: UnsafePointer<sockaddr>) -> String? {
        guard address.pointee.sa_len > 0 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                          nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    static func numericAddress(_ address: UnsafePointer<sockaddr>, mask: UnsafePointer<sockaddr>?) -> String? {
        guard let host = numericHost(address) else { return nil }
        let family = Int32(address.pointee.sa_family)
        let prefix = mask.flatMap { prefixLength(mask: $0, family: family) }
        return host + (prefix.map { "/\($0)" } ?? "")
    }

    private struct Interface {
        let name: String
        let flags: UInt32
        var index: UInt32 = 0
        var type: UInt8 = 0
        var mac: String?
        var v4: [String] = []
        var v6: [String] = []
        var broadcast: [String] = []
        var peers: [String] = []

        mutating func add(_ entry: ifaddrs, address: UnsafePointer<sockaddr>) {
            let family = Int32(address.pointee.sa_family)
            if family == AF_LINK {
                guard let dataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data),
                      Int(address.pointee.sa_len) >= dataOffset else { return }
                let link = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_dl.self)
                index = UInt32(link.pointee.sdl_index)
                type = link.pointee.sdl_type
                let length = Int(link.pointee.sdl_alen)
                let offset = dataOffset + Int(link.pointee.sdl_nlen)
                guard [6, 8].contains(length), offset + length <= Int(address.pointee.sa_len) else { return }
                let octets = UnsafeRawBufferPointer(start: UnsafeRawPointer(address).advanced(by: offset), count: length)
                guard octets.contains(where: { $0 != 0 }) else { return }
                let text = octets.map { String(format: "%02x", $0) }.joined(separator: ":")
                if text != "02:00:00:00:00:00" { mac = text }
                return
            }
            guard family == AF_INET || family == AF_INET6,
                  let cidr = numericAddress(address, mask: entry.ifa_netmask) else { return }
            if family == AF_INET {
                if !v4.contains(cidr) { v4.append(cidr) }
            } else if !v6.contains(cidr) { v6.append(cidr) }

            if let destination = entry.ifa_dstaddr, destination.pointee.sa_family == address.pointee.sa_family,
               let value = numericHost(destination) {
                if flags & UInt32(IFF_POINTOPOINT) != 0 {
                    if !peers.contains(value) { peers.append(value) }
                } else if flags & UInt32(IFF_BROADCAST) != 0, !broadcast.contains(value) { broadcast.append(value) }
            }
        }

        func group(wifi: CWInterface?, link: Bool?) -> EnvironmentGroup {
            let kind = kind(isWiFi: wifi != nil)
            let state = flags & UInt32(IFF_UP) != 0 ? NSLocalizedString("已启用", comment: "") : NSLocalizedString("已停用", comment: "")
            var fields: [EnvironmentField] = []
            if let wifi { fields.append(contentsOf: EnvironmentInterfaces.wifiFields(wifi)) }
            if let link { fields.append(EnvironmentField(NSLocalizedString("链路", comment: ""), link ? NSLocalizedString("已连接", comment: "") : NSLocalizedString("未连接", comment: ""))) }
            fields.append(EnvironmentField(NSLocalizedString("运行状态", comment: ""), flags & UInt32(IFF_RUNNING) != 0 ? NSLocalizedString("运行中", comment: "") : NSLocalizedString("未运行", comment: "")))
            for (label, values) in [("IPv4", v4), ("IPv6", v6), (NSLocalizedString("广播地址", comment: ""), broadcast), (NSLocalizedString("点对点对端", comment: ""), peers)] where !values.isEmpty {
                fields.append(EnvironmentField(label, values.joined(separator: "\n")))
            }
            if let mac { fields.append(EnvironmentField(NSLocalizedString("MAC 地址", comment: ""), mac)) }
            if index > 0 {
                fields.append(EnvironmentField(NSLocalizedString("接口索引", comment: ""), String(index)))
                if var record = InterfaceTrafficReader.interfaceData(index: index),
                   withUnsafeBytes(of: &record.ifmd_name, { $0.prefix { $0 != 0 }.elementsEqual(name.utf8) }) {
                    fields.append(contentsOf: EnvironmentInterfaces.statistics(record))
                }
            }
            return EnvironmentGroup(id: name, title: name, symbol: kind.symbol, summary: "\(kind.label) · \(state)", fields: fields)
        }

        private func kind(isWiFi: Bool) -> (label: String, symbol: String) {
            if isWiFi { return ("Wi-Fi", "wifi") }
            if name.hasPrefix("utun") { return (NSLocalizedString("隧道", comment: ""), "arrow.left.arrow.right") }
            if name.hasPrefix("bridge") { return (NSLocalizedString("网桥", comment: ""), "point.3.connected.trianglepath.dotted") }
            if name.hasPrefix("awdl") { return (NSLocalizedString("无线直连", comment: ""), "antenna.radiowaves.left.and.right") }
            if name.hasPrefix("llw") { return (NSLocalizedString("低延迟无线", comment: ""), "antenna.radiowaves.left.and.right") }
            switch Int32(type) {
            case IFT_LOOP: return (NSLocalizedString("回环", comment: ""), "arrow.triangle.2.circlepath")
            case IFT_BRIDGE: return (NSLocalizedString("网桥", comment: ""), "point.3.connected.trianglepath.dotted")
            case IFT_GIF, IFT_STF: return (NSLocalizedString("隧道", comment: ""), "arrow.left.arrow.right")
            case IFT_L2VLAN: return ("VLAN", "network")
            case IFT_PPP: return ("PPP", "arrow.left.arrow.right")
            case IFT_ETHER: return (NSLocalizedString("以太网类型", comment: ""), "cable.connector")
            case IFT_CELLULAR: return (NSLocalizedString("蜂窝网络", comment: ""), "antenna.radiowaves.left.and.right")
            default: return (NSLocalizedString("网络接口", comment: ""), "network")
            }
        }
    }

    private static func statistics(_ record: ifmibdata) -> [EnvironmentField] {
        let data = record.ifmd_data
        var fields: [EnvironmentField] = []
        if data.ifi_mtu > 0 { fields.append(EnvironmentField("MTU", "\(data.ifi_mtu) B")) }
        if data.ifi_baudrate > 0 { fields.append(EnvironmentField(NSLocalizedString("标称链路速率", comment: ""), "\(data.ifi_baudrate.formatted()) bit/s")) }
        fields += [
            EnvironmentField(NSLocalizedString("累计接收", comment: ""), "\(data.ifi_ibytes.formatted()) B"),
            EnvironmentField(NSLocalizedString("累计发送", comment: ""), "\(data.ifi_obytes.formatted()) B"),
            EnvironmentField(NSLocalizedString("接收包 / 发送包", comment: ""), "\(data.ifi_ipackets.formatted()) / \(data.ifi_opackets.formatted())"),
            EnvironmentField(NSLocalizedString("接收错误 / 发送错误", comment: ""), "\(data.ifi_ierrors.formatted()) / \(data.ifi_oerrors.formatted())"),
            EnvironmentField(NSLocalizedString("接收队列丢包 / 发送队列丢包", comment: ""), "\(data.ifi_iqdrops.formatted()) / \(record.ifmd_snd_drops.formatted())")
        ]
        return fields
    }

    private static func wifiFields(_ wifi: CWInterface) -> [EnvironmentField] {
        let power = wifi.powerOn()
        var fields = [EnvironmentField(NSLocalizedString("Wi-Fi 电源", comment: ""), power ? NSLocalizedString("开启", comment: "") : NSLocalizedString("关闭", comment: ""))]
        guard power else { return fields }
        let mode = wifi.interfaceMode()
        // A nil SSID can mean location access is unavailable even on an associated Mac.
        guard mode != .none else { return fields }
        let operatingMode: String? = switch mode {
        case .station: NSLocalizedString("客户端", comment: "")
        case .hostAP: NSLocalizedString("接入点", comment: "")
        case .IBSS: NSLocalizedString("点对点（IBSS）", comment: "")
        default: nil
        }
        if let operatingMode { fields.append(EnvironmentField(NSLocalizedString("无线模式", comment: ""), operatingMode)) }
        let ssid = wifi.ssid()
        let bssid = wifi.bssid()
        fields.append(EnvironmentField("SSID", ssid.flatMap { $0.isEmpty ? nil : $0 } ?? NSLocalizedString("未提供", comment: "")))
        let hiddenBSSIDs = ["", "00:00:00:00:00:00", "02:00:00:00:00:00"]
        fields.append(EnvironmentField("BSSID", bssid.flatMap { hiddenBSSIDs.contains($0) ? nil : $0 } ?? NSLocalizedString("未提供", comment: "")))
        if let country = wifi.countryCode(), !country.isEmpty { fields.append(EnvironmentField(NSLocalizedString("国家或地区代码", comment: ""), country)) }
        if let value = security(wifi.security()) { fields.append(EnvironmentField(NSLocalizedString("安全模式", comment: ""), value)) }
        if let value = phy(wifi.activePHYMode()) { fields.append(EnvironmentField(NSLocalizedString("无线协议", comment: ""), value)) }
        if let channel = wifi.wlanChannel(), channel.channelNumber > 0 {
            fields.append(EnvironmentField(NSLocalizedString("信道", comment: ""), String(channel.channelNumber)))
            let band: String? = switch channel.channelBand {
            case .band2GHz: "2.4 GHz"
            case .band5GHz: "5 GHz"
            case .band6GHz: "6 GHz"
            default: nil
            }
            if let band { fields.append(EnvironmentField(NSLocalizedString("频段", comment: ""), band)) }
            let width: Int? = switch channel.channelWidth {
            case .width20MHz: 20
            case .width40MHz: 40
            case .width80MHz: 80
            case .width160MHz: 160
            default: nil
            }
            if let width { fields.append(EnvironmentField(NSLocalizedString("信道宽度", comment: ""), "\(width) MHz")) }
        }
        let signal = wifi.rssiValue()
        let noise = wifi.noiseMeasurement()
        if signal < 0 { fields.append(EnvironmentField(NSLocalizedString("信号强度（RSSI）", comment: ""), "\(signal) dBm")) }
        if noise < 0 { fields.append(EnvironmentField(NSLocalizedString("噪声", comment: ""), "\(noise) dBm")) }
        let powerMW = wifi.transmitPower()
        if powerMW > 0 { fields.append(EnvironmentField(NSLocalizedString("发射功率", comment: ""), "\(powerMW) mW")) }
        if signal < 0 && noise < 0 { fields.append(EnvironmentField(NSLocalizedString("信噪比", comment: ""), "\(signal - noise) dB")) }
        let rate = wifi.transmitRate()
        if rate.isFinite, rate > 0 {
            fields.append(EnvironmentField(NSLocalizedString("无线链路发送速率", comment: ""), "\(rate.formatted(.number.precision(.fractionLength(0...1)))) Mbps"))
        }
        return fields
    }

    private static func phy(_ mode: CWPHYMode) -> String? {
        switch mode {
        case .mode11a: "802.11a"
        case .mode11b: "802.11b"
        case .mode11g: "802.11g"
        case .mode11n: "802.11n"
        case .mode11ac: "802.11ac"
        case .mode11ax: "802.11ax"
        case .mode11be: "802.11be"
        default: nil
        }
    }

    private static func security(_ mode: CWSecurity) -> String? {
        switch mode {
        case .none: NSLocalizedString("开放网络", comment: "")
        case .WEP: "WEP"
        case .dynamicWEP: NSLocalizedString("动态 WEP", comment: "")
        case .wpaPersonal: NSLocalizedString("WPA 个人级", comment: "")
        case .wpa2Personal: NSLocalizedString("WPA2 个人级", comment: "")
        case .wpa3Personal: NSLocalizedString("WPA3 个人级", comment: "")
        case .wpaEnterprise: NSLocalizedString("WPA 企业级", comment: "")
        case .wpa2Enterprise: NSLocalizedString("WPA2 企业级", comment: "")
        case .wpa3Enterprise: NSLocalizedString("WPA3 企业级", comment: "")
        case .wpaPersonalMixed: NSLocalizedString("WPA / WPA2 个人级", comment: "")
        case .wpaEnterpriseMixed: NSLocalizedString("WPA / WPA2 企业级", comment: "")
        case .wpa3Transition: NSLocalizedString("WPA2 / WPA3 过渡模式", comment: "")
        case .personal: NSLocalizedString("个人级", comment: "")
        case .enterprise: NSLocalizedString("企业级", comment: "")
        case .OWE: NSLocalizedString("增强型开放网络（OWE）", comment: "")
        case .oweTransition: NSLocalizedString("OWE 过渡模式", comment: "")
        default: nil
        }
    }
}
