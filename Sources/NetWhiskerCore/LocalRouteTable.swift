import Foundation

public struct LocalRoute: Identifiable, Equatable, Sendable {
    public let family: String
    public let destination: String
    public let gateway: String
    public let interface: String
    public let flags: String
    public let expires: String?
    public var id: String { [family, destination, gateway, interface, flags].joined(separator: "|") }
}

public enum LocalRouteTable {
    @concurrent public static func read() async throws -> [LocalRoute] {
        try Task.checkCancellation()
        let report = try LocalNetworkReport.routes.read()
        try Task.checkCancellation()
        return parse(report)
    }

    static func parse(_ report: String) -> [LocalRoute] {
        var family: String?
        var seen: Set<String> = []
        var result: [LocalRoute] = []
        for line in report.split(whereSeparator: \.isNewline) {
            switch line {
            case "Internet:": family = "IPv4"; continue
            case "Internet6:": family = "IPv6"; continue
            default:
                if line.last == ":" { family = nil }
            }
            guard let family else { continue }
            let columns = line.split(whereSeparator: \.isWhitespace)
            guard columns.count >= 4, columns[0] != "Destination" else { continue }
            let entry = LocalRoute(family: family, destination: String(columns[0]), gateway: String(columns[1]),
                                   interface: String(columns[3]), flags: String(columns[2]),
                                   expires: columns.count > 4 ? String(columns[4]) : nil)
            if seen.insert(entry.id).inserted { result.append(entry) }
        }
        return result
    }
}
