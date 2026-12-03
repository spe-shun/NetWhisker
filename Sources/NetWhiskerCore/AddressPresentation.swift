import Foundation

/// Addresses sharing exactly the same family, route and geolocation presentation.
/// Grouping never merges or summarizes different IP values.
public struct AddressGroup: Identifiable, Sendable, Equatable {
    public let family: String
    public let interface: String?
    public let routeError: String?
    public let location: IPLocationResult
    public let addresses: [AddressResult]

    /// Length-prefixed components preserve nil/empty distinctions and avoid separator collisions.
    /// Identity stays stable when the group gains, loses or reorders addresses.
    public var id: String {
        presentationIdentity(family: family, interface: interface, routeError: routeError, location: location)
    }

    public init(family: String, interface: String?, routeError: String?, location: IPLocationResult, addresses: [AddressResult]) {
        self.family = family
        self.interface = interface
        self.routeError = routeError
        self.location = location
        self.addresses = addresses
    }
}

public enum AddressPresentation {
    public static func groups(_ addresses: [AddressResult]) -> [AddressGroup] {
        // Sort before deduplication so input order cannot change the visible order or identity.
        // If conflicting entries repeat an IP, choose a deterministic representative.
        let sorted = addresses.sorted { lhs, rhs in
            let left = (familyRank(lhs.family), lhs.family, lhs.ip, identity(of: lhs))
            let right = (familyRank(rhs.family), rhs.family, rhs.ip, identity(of: rhs))
            return left < right
        }
        var seenIPs = Set<String>()
        var grouped: [String: [AddressResult]] = [:]
        var order: [String] = []
        for address in sorted where seenIPs.insert(address.ip).inserted {
            let key = identity(of: address)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(address)
        }
        return order.compactMap { key in
            guard let members = grouped[key], let first = members.first else { return nil }
            return AddressGroup(family: first.family, interface: first.interface, routeError: first.routeError,
                                location: first.location, addresses: members)
        }
    }

    private static func identity(of address: AddressResult) -> String {
        presentationIdentity(family: address.family, interface: address.interface,
                             routeError: address.routeError, location: address.location)
    }
    private static func familyRank(_ family: String) -> Int {
        switch family {
        case "IPv4": 0
        case "IPv6": 1
        default: 2
        }
    }
}

private func presentationIdentity(family: String, interface: String?, routeError: String?, location: IPLocationResult) -> String {
    let fields: [String?] = [family, interface, routeError, location.status.rawValue, location.text]
    return fields.map { field in
        guard let field else { return "-" }
        return "\(field.utf8.count):\(field)"
    }.joined(separator: "|")
}
