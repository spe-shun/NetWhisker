import Testing
@testable import NetWhiskerCore

struct AddressPresentationTests {
    @Test func eightDistinctIPsKeepAllValuesWhileSharingRouteAndError() throws {
        let values = (150...157).map { "142.251.\($0).119" }
        let addresses = values.reversed().map { address($0) }
        let groups = AddressPresentation.groups(addresses)
        let group = try #require(groups.first)
        #expect(groups.count == 1)
        #expect(group.addresses.map(\.ip) == values)
        #expect(group.interface == "utun1024")
        #expect(group.location == blocked)
    }

    @Test func identicalIPsAreTheOnlyValuesDeduplicated() throws {
        let first = address("142.251.150.119")
        let second = address("142.251.151.119")
        let groups = AddressPresentation.groups([first, second, first, second])
        #expect(groups.count == 1)
        #expect(try #require(groups.first).addresses == [first, second])
    }

    @Test func distinctRoutesAndLocationsStaySeparate() {
        let addresses = [
            address("1.1.1.1", interface: "en0"),
            address("1.1.1.2", interface: "utun1024"),
            address("1.1.1.3", interface: "utun1024", location: .init(text: "United States", status: .available)),
            address("1.1.1.4", interface: "utun1024", location: .init(text: "Japan", status: .available))
        ]
        #expect(AddressPresentation.groups(addresses).count == 4)
    }

    @Test func routeErrorsAndLocationStatusUseExactEquality() {
        let addresses = [
            address("1.1.1.1", interface: nil, routeError: "路由查询超时"),
            address("1.1.1.2", interface: nil, routeError: "系统未返回路由接口"),
            address("1.1.1.3", location: .init(text: "同一文本", status: .failed)),
            address("1.1.1.4", location: .init(text: "同一文本", status: .rateLimited)),
            address("1.1.1.5", interface: nil, routeError: nil),
            address("1.1.1.6", interface: nil, routeError: "")
        ]
        #expect(AddressPresentation.groups(addresses).count == 6)
    }

    @Test func IPv6RemainsVisibleAndFollowsIPv4() {
        let addresses = [
            address("2606:4700:4700::1111", family: "IPv6"),
            address("8.8.8.8"),
            address("2001:4860:4860::8888", family: "IPv6"),
            address("1.1.1.1")
        ]
        let groups = AddressPresentation.groups(addresses)
        #expect(groups.map(\.family) == ["IPv4", "IPv6"])
        #expect(groups.flatMap(\.addresses).map(\.ip) == ["1.1.1.1", "8.8.8.8", "2001:4860:4860::8888", "2606:4700:4700::1111"])
        #expect(groups == AddressPresentation.groups(addresses.reversed()))
    }

    @Test func identityIsStableWhenIPsChangeAndDoesNotCollapseOptionalFields() throws {
        let first = try #require(AddressPresentation.groups([address("1.1.1.1")]).first)
        let expanded = try #require(AddressPresentation.groups([address("1.1.1.2"), address("1.1.1.1")]).first)
        #expect(first.id == expanded.id)
        let withNil = try #require(AddressPresentation.groups([address("1.1.1.1", interface: nil)]).first)
        let withEmpty = try #require(AddressPresentation.groups([address("1.1.1.1", interface: "")]).first)
        #expect(withNil.id != withEmpty.id)
    }

    @Test func emptyInputHasNoGroups() { #expect(AddressPresentation.groups([]).isEmpty) }

    private var blocked: IPLocationResult { .init(text: "DB-IP：TEMPORARY_BLOCKED：service abuse detected", status: .rateLimited) }
    private func address(_ ip: String, family: String = "IPv4", interface: String? = "utun1024", routeError: String? = nil, location: IPLocationResult? = nil) -> AddressResult {
        .init(ip: ip, family: family, interface: interface, routeError: routeError, location: location ?? blocked)
    }
}
