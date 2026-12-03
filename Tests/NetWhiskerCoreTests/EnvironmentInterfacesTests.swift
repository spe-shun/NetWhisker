import Darwin
import Testing
@testable import NetWhiskerCore

@Suite("环境接口地址")
struct EnvironmentInterfacesTests {
    @Test func IPv4NetmasksHandleShortAndNonContiguousRepresentations() {
        func prefix(_ dotted: String, length: Int = MemoryLayout<sockaddr_in>.size) -> Int? {
            var mask = sockaddr_in()
            mask.sin_len = UInt8(length)
            _ = inet_pton(AF_INET, dotted, &mask.sin_addr)
            return withUnsafePointer(to: &mask) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    EnvironmentInterfaces.prefixLength(mask: $0, family: AF_INET)
                }
            }
        }
        #expect(prefix("0.0.0.0", length: 0) == 0)
        #expect(prefix("255.255.255.0", length: 7) == 24)
        #expect(prefix("255.255.255.254") == 31)
        #expect(prefix("255.255.255.255") == 32)
        #expect(prefix("255.0.255.0") == nil)
    }

    @Test func IPv6NetmasksIncludeBitsBeyondFirst64() {
        var mask = sockaddr_in6()
        mask.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        _ = inet_pton(AF_INET6, "ffff:ffff:ffff:ffff:ffff:8000::", &mask.sin6_addr)
        let prefix = withUnsafePointer(to: &mask) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                EnvironmentInterfaces.prefixLength(mask: $0, family: AF_INET6)
            }
        }
        #expect(prefix == 81)
    }
}
