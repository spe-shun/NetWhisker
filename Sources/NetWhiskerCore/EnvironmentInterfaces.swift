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
                NSLocalizedDescriptionKey: "无法读取网络接口（\(String(cString: strerror(code)))，errno \(code)）"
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
            let state = flags & UInt32(IFF_UP) != 0 ? "已启用" : "已停用"
            var fields: [EnvironmentField] = []
            if let wifi { fields.append(contentsOf: EnvironmentInterfaces.wifiFields(wifi)) }
            if let link { fields.append(EnvironmentField("链路", link ? "已连接" : "未连接")) }
            fields.append(EnvironmentField("运行状态", flags & UInt32(IFF_RUNNING) != 0 ? "运行中" : "未运行"))
            for (label, values) in [("IPv4", v4), ("IPv6", v6), ("广播地址", broadcast), ("点对点对端", peers)] where !values.isEmpty {
                fields.append(EnvironmentField(label, values.joined(separator: "\n")))
            }
            if let mac { fields.append(EnvironmentField("MAC 地址", mac)) }
            if index > 0 {
                fields.append(EnvironmentField("接口索引", String(index)))
                if var record = InterfaceTrafficReader.interfaceData(index: index),
                   withUnsafeBytes(of: &record.ifmd_name, { $0.prefix { $0 != 0 }.elementsEqual(name.utf8) }) {
                    fields.append(contentsOf: EnvironmentInterfaces.statistics(record))
                }
            }
            return EnvironmentGroup(id: name, title: name, symbol: kind.symbol, summary: "\(kind.label) · \(state)", fields: fields)
        }

        private func kind(isWiFi: Bool) -> (label: String, symbol: String) {
            if isWiFi { return ("Wi-Fi", "wifi") }
            if name.hasPrefix("utun") { return ("隧道", "arrow.left.arrow.right") }
            if name.hasPrefix("bridge") { return ("网桥", "point.3.connected.trianglepath.dotted") }
            if name.hasPrefix("awdl") { return ("无线直连", "antenna.radiowaves.left.and.right") }
            if name.hasPrefix("llw") { return ("低延迟无线", "antenna.radiowaves.left.and.right") }
            switch Int32(type) {
            case IFT_LOOP: return ("回环", "arrow.triangle.2.circlepath")
            case IFT_BRIDGE: return ("网桥", "point.3.connected.trianglepath.dotted")
            case IFT_GIF, IFT_STF: return ("隧道", "arrow.left.arrow.right")
            case IFT_L2VLAN: return ("VLAN", "network")
            case IFT_PPP: return ("PPP", "arrow.left.arrow.right")
            case IFT_ETHER: return ("以太网类型", "cable.connector")
            case IFT_CELLULAR: return ("蜂窝网络", "antenna.radiowaves.left.and.right")
            default: return ("网络接口", "network")
            }
        }
    }

    private static func statistics(_ record: ifmibdata) -> [EnvironmentField] {
        let data = record.ifmd_data
        var fields: [EnvironmentField] = []
        if data.ifi_mtu > 0 { fields.append(EnvironmentField("MTU", "\(data.ifi_mtu) B")) }
        if data.ifi_baudrate > 0 { fields.append(EnvironmentField("标称链路速率", "\(data.ifi_baudrate.formatted()) bit/s")) }
        fields += [
            EnvironmentField("累计接收", "\(data.ifi_ibytes.formatted()) B"),
            EnvironmentField("累计发送", "\(data.ifi_obytes.formatted()) B"),
            EnvironmentField("接收包 / 发送包", "\(data.ifi_ipackets.formatted()) / \(data.ifi_opackets.formatted())"),
            EnvironmentField("接收错误 / 发送错误", "\(data.ifi_ierrors.formatted()) / \(data.ifi_oerrors.formatted())"),
            EnvironmentField("接收队列丢包 / 发送队列丢包", "\(data.ifi_iqdrops.formatted()) / \(record.ifmd_snd_drops.formatted())")
        ]
        return fields
    }

    private static func wifiFields(_ wifi: CWInterface) -> [EnvironmentField] {
        let power = wifi.powerOn()
        var fields = [EnvironmentField("Wi-Fi 电源", power ? "开启" : "关闭")]
        guard power else { return fields }
        let mode = wifi.interfaceMode()
        // A nil SSID can mean location access is unavailable even on an associated Mac.
        guard mode != .none else { return fields }
        let operatingMode: String? = switch mode {
        case .station: "客户端"
        case .hostAP: "接入点"
        case .IBSS: "点对点（IBSS）"
        default: nil
        }
        if let operatingMode { fields.append(EnvironmentField("无线模式", operatingMode)) }
        let ssid = wifi.ssid()
        let bssid = wifi.bssid()
        fields.append(EnvironmentField("SSID", ssid.flatMap { $0.isEmpty ? nil : $0 } ?? "未提供"))
        let hiddenBSSIDs = ["", "00:00:00:00:00:00", "02:00:00:00:00:00"]
        fields.append(EnvironmentField("BSSID", bssid.flatMap { hiddenBSSIDs.contains($0) ? nil : $0 } ?? "未提供"))
        if let country = wifi.countryCode(), !country.isEmpty { fields.append(EnvironmentField("国家或地区代码", country)) }
        if let value = security(wifi.security()) { fields.append(EnvironmentField("安全模式", value)) }
        if let value = phy(wifi.activePHYMode()) { fields.append(EnvironmentField("无线协议", value)) }
        if let channel = wifi.wlanChannel(), channel.channelNumber > 0 {
            fields.append(EnvironmentField("信道", String(channel.channelNumber)))
            let band: String? = switch channel.channelBand {
            case .band2GHz: "2.4 GHz"
            case .band5GHz: "5 GHz"
            case .band6GHz: "6 GHz"
            default: nil
            }
            if let band { fields.append(EnvironmentField("频段", band)) }
            let width: Int? = switch channel.channelWidth {
            case .width20MHz: 20
            case .width40MHz: 40
            case .width80MHz: 80
            case .width160MHz: 160
            default: nil
            }
            if let width { fields.append(EnvironmentField("信道宽度", "\(width) MHz")) }
        }
        let signal = wifi.rssiValue()
        let noise = wifi.noiseMeasurement()
        if signal < 0 { fields.append(EnvironmentField("信号强度（RSSI）", "\(signal) dBm")) }
        if noise < 0 { fields.append(EnvironmentField("噪声", "\(noise) dBm")) }
        let powerMW = wifi.transmitPower()
        if powerMW > 0 { fields.append(EnvironmentField("发射功率", "\(powerMW) mW")) }
        if signal < 0 && noise < 0 { fields.append(EnvironmentField("信噪比", "\(signal - noise) dB")) }
        let rate = wifi.transmitRate()
        if rate.isFinite, rate > 0 {
            fields.append(EnvironmentField("无线链路发送速率", "\(rate.formatted(.number.precision(.fractionLength(0...1)))) Mbps"))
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
        case .none: "开放网络"
        case .WEP: "WEP"
        case .dynamicWEP: "动态 WEP"
        case .wpaPersonal: "WPA 个人级"
        case .wpa2Personal: "WPA2 个人级"
        case .wpa3Personal: "WPA3 个人级"
        case .wpaEnterprise: "WPA 企业级"
        case .wpa2Enterprise: "WPA2 企业级"
        case .wpa3Enterprise: "WPA3 企业级"
        case .wpaPersonalMixed: "WPA / WPA2 个人级"
        case .wpaEnterpriseMixed: "WPA / WPA2 企业级"
        case .wpa3Transition: "WPA2 / WPA3 过渡模式"
        case .personal: "个人级"
        case .enterprise: "企业级"
        case .OWE: "增强型开放网络（OWE）"
        case .oweTransition: "OWE 过渡模式"
        default: nil
        }
    }
}
