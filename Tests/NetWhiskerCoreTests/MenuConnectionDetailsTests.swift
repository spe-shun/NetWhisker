import Darwin
import Testing
@testable import NetWhiskerCore

struct MenuConnectionDetailsTests {
    @Test func usesTheSystemMediaTypeAndDistinguishesIdentifiedUSBTethering() {
        #expect(MenuConnectionDetails.kind(hardware: "AirPort", interfaceType: nil) == .wifi)
        #expect(MenuConnectionDetails.kind(hardware: nil, interfaceType: .wifi) == .wifi)
        #expect(MenuConnectionDetails.kind(hardware: nil, interfaceType: .wiredEthernet) == .ethernet)
        #expect(MenuConnectionDetails.kind(hardware: "Ethernet", interfaceType: .wiredEthernet,
                                          systemName: "iPhone USB") == .hotspot)
        #expect(MenuConnectionDetails.kind(hardware: "Ethernet", interfaceType: nil,
                                          systemName: "USB Ethernet") == .ethernet)
        #expect(MenuConnectionDetails.kind(hardware: nil, interfaceType: .cellular) == .cellular)
        #expect(MenuConnectionDetails.kind(hardware: nil, interfaceType: .other) == .other)
    }

    @Test func prefersUsableAddressesWhileKeepingEveryFamilyAndScope() {
        let ipv4 = ["169.254.4.5/16", "192.0.2.3/24", "192.0.2.3/24"]
        #expect(MenuConnectionDetails.preferredAddresses(ipv4, family: AF_INET) == ["192.0.2.3/24", "169.254.4.5/16"])
        let ipv6 = ["fe80::12%en0/64", "fd12::8/64", "2001:db8::6/64", "fe80::12%en0/64", "2001:db8::7/64"]
        #expect(MenuConnectionDetails.preferredAddresses(ipv6, family: AF_INET6)
                == ["2001:db8::6/64", "2001:db8::7/64", "fd12::8/64", "fe80::12%en0/64"])
    }

    @Test func convertsActiveEthernetSubtypesToMegabits() {
        #expect(MenuConnectionDetails.ethernetRate(for: "1000baseT") == 1_000)
        #expect(MenuConnectionDetails.ethernetRate(for: "2500Base-T") == 2_500)
        #expect(MenuConnectionDetails.ethernetRate(for: "2.5GBase-T") == 2_500)
        #expect(MenuConnectionDetails.ethernetRate(for: "10Gbase-T") == 10_000)
        #expect(MenuConnectionDetails.ethernetRate(for: "100M-SGMII") == 100)
        #expect(MenuConnectionDetails.ethernetRate(for: "autoselect") == nil)
    }
}
