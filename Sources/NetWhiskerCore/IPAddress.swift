import Darwin
import Foundation

/// A numeric address. Only globally routable addresses may leave the device for geolocation.
public struct IPAddress: Sendable, Hashable {
    public let value: String
    public let family: String
    public let nonPublicReason: String?
    public var isPublic: Bool { nonPublicReason == nil }
    public var browserLeaksURL: URL? {
        isPublic ? URL(string: "https://browserleaks.com/ip/\(value)") : nil
    }

    public init?(_ text: String) {
        // Preserve the scope for route lookup, but never send scoped addresses to geolocation.
        let pieces = text.split(separator: "%", omittingEmptySubsequences: false)
        guard pieces.count <= 2, let numeric = pieces.first else { return nil }
        var v4 = in_addr()
        if pieces.count == 1, inet_pton(AF_INET, String(numeric), &v4) == 1 {
            let bytes = withUnsafeBytes(of: &v4) { Array($0) }
            value = bytes.map(String.init).joined(separator: ".")
            family = "IPv4"
            nonPublicReason = Self.ipv4Reason(bytes)
            return
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, String(numeric), &v6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        value = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self) + (pieces.count == 2 ? "%" + pieces[1] : "")
        family = "IPv6"
        nonPublicReason = pieces.count == 2 ? NSLocalizedString("带接口作用域的地址", comment: "") : Self.ipv6Reason(bytes)
    }

    private static func ipv4Reason(_ b: [UInt8]) -> String? {
        if b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) { return NSLocalizedString("私网地址", comment: "") }
        if b[0] == 127 { return NSLocalizedString("回环地址", comment: "") }
        if b[0] == 169 && b[1] == 254 { return NSLocalizedString("链路本地地址", comment: "") }
        if b[0] == 100 && (64...127).contains(b[1]) { return NSLocalizedString("共享地址", comment: "") }
        if b[0] == 198 && (b[1] == 18 || b[1] == 19) { return NSLocalizedString("保留地址（基准测试网段）", comment: "") }
        if b[0] == 0 || b[0] >= 224 ||
            (b[0] == 192 && b[1] == 0 && (b[2] == 0 || b[2] == 2)) ||
            (b[0] == 192 && b[1] == 88 && b[2] == 99) ||
            (b[0] == 198 && b[1] == 51 && b[2] == 100) ||
            (b[0] == 203 && b[1] == 0 && b[2] == 113) { return NSLocalizedString("保留地址", comment: "") }
        return nil
    }

    private static func ipv6Reason(_ b: [UInt8]) -> String? {
        if b.dropLast().allSatisfy({ $0 == 0 }) && b[15] == 1 { return NSLocalizedString("回环地址", comment: "") }
        if b.allSatisfy({ $0 == 0 }) { return NSLocalizedString("未指定地址", comment: "") }
        if b[0] & 0xfe == 0xfc { return NSLocalizedString("私网地址", comment: "") }
        if b[0] == 0xfe && b[1] & 0xc0 == 0x80 { return NSLocalizedString("链路本地地址", comment: "") }
        if b[0] == 0xff { return NSLocalizedString("组播地址", comment: "") }
        // IPv4-mapped IPv6: classify the embedded address, including loopback and private ranges.
        if b.prefix(10).allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
            return ipv4Reason(Array(b.suffix(4))) ?? NSLocalizedString("IPv4 映射地址", comment: "")
        }
        // Conservatively exclude protocol assignments, transition and documentation prefixes.
        if b[0] == 0x20 && b[1] == 0x01 && b[2] < 2 { return NSLocalizedString("保留地址", comment: "") }
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8 { return NSLocalizedString("文档示例地址", comment: "") }
        if b[0] == 0x20 && b[1] == 0x02 { return NSLocalizedString("IPv6 过渡地址", comment: "") }
        if b[0] == 0x3f && b[1] == 0xff && b[2] & 0xf0 == 0 { return NSLocalizedString("文档示例地址", comment: "") }
        if b[0] & 0xe0 != 0x20 { return NSLocalizedString("保留地址", comment: "") }
        return nil
    }
}
