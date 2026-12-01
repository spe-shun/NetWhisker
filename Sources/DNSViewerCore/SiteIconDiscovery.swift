import Foundation

public struct SiteIconCandidate: Sendable, Equatable {
    public enum Purpose: Sendable, Equatable { case any, maskable }
    public let url: URL
    public let mediaType: String?
    /// Valid declared square sizes. Unknown dimensions do not exclude a candidate.
    public let pixelSizes: [Int]
    public let isScalable: Bool
    public let purpose: Purpose
    public init(url: URL, mediaType: String? = nil, pixelSizes: [Int] = [], isScalable: Bool = false, purpose: Purpose = .any) {
        self.url = url; self.mediaType = mediaType; self.pixelSizes = pixelSizes
        self.isScalable = isScalable; self.purpose = purpose
    }
}

public struct SiteIconDiscoveryResult: Sendable, Equatable {
    public let icons: [SiteIconCandidate]
    public let manifests: [URL]
    public init(icons: [SiteIconCandidate], manifests: [URL]) { self.icons = icons; self.manifests = manifests }
}

/// Bounded, offline discovery. URL acceptance remains shared with the download layer.
public enum SiteIconDiscovery {
    public static func html(_ html: String, baseURL: URL, limit: Int = 8) -> SiteIconDiscoveryResult {
        let head = headContents(html)
        guard let expression = try? NSRegularExpression(pattern: #"<([a-zA-Z][a-zA-Z0-9:-]*)\b(?:"[^"]*"|'[^']*'|[^'">])*?>"#, options: .caseInsensitive) else {
            return .init(icons: [], manifests: [])
        }
        let source = head as NSString
        let tags = expression.matches(in: head, range: NSRange(location: 0, length: source.length)).prefix(256).compactMap { match -> (String, [String: String])? in
            guard match.range.length <= 8_192 else { return nil }
            let name = source.substring(with: match.range(at: 1)).lowercased()
            guard name == "base" || name == "link" else { return nil }
            return (name, attributes(source.substring(with: match.range)))
        }
        // The first base href applies to all links, even links appearing earlier in the head.
        let firstBase = tags.first { $0.0 == "base" && $0.1["href"] != nil }?.1["href"]
        let documentBase = firstBase.flatMap { acceptedURL($0, relativeTo: baseURL) } ?? baseURL
        var icons: [SiteIconCandidate] = []
        var manifests: [URL] = []
        for (tag, values) in tags where tag == "link" {
            let rel = tokens(values["rel"] ?? "")
            guard let href = values["href"], let url = acceptedURL(href, relativeTo: documentBase) else { continue }
            if rel.contains("manifest"), manifests.count < 2, !manifests.contains(url) { manifests.append(url) }
            if !rel.isDisjoint(with: ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"]) {
                icons.append(candidate(url: url, sizes: values["sizes"], type: values["type"], purpose: .any))
            }
        }
        return .init(icons: ranked(icons, limit: limit), manifests: manifests)
    }

    public static func manifest(_ data: Data, baseURL: URL, limit: Int = 8) -> [SiteIconCandidate] {
        guard data.count <= 512 * 1_024,
              let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let images = document["icons"] as? [Any] else { return [] }
        var icons: [SiteIconCandidate] = []
        for item in images.prefix(128) {
            guard let item = item as? [String: Any], let src = item["src"] as? String,
                  let url = acceptedURL(src, relativeTo: baseURL) else { continue }
            let purposes = tokens(item["purpose"] as? String ?? "any")
            let purpose: SiteIconCandidate.Purpose
            if purposes.isEmpty || purposes.contains("any") { purpose = .any }
            else if purposes.contains("maskable") { purpose = .maskable }
            else { continue } // A monochrome-only asset is not a full-color site icon.
            icons.append(candidate(url: url, sizes: item["sizes"] as? String,
                                   type: item["type"] as? String, purpose: purpose))
        }
        return ranked(icons, limit: limit)
    }

    private static func candidate(url: URL, sizes: String?, type: String?, purpose: SiteIconCandidate.Purpose) -> SiteIconCandidate {
        let declared = tokens(sizes ?? "")
        let dimensions = declared.compactMap { size -> Int? in
            let parts = size.split(separator: "x", omittingEmptySubsequences: false)
            guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
                  width == height, (1...16_384).contains(width) else { return nil }
            return width
        }.sorted()
        let mediaType = type?.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return .init(url: url, mediaType: mediaType?.isEmpty == false ? mediaType : nil,
                     pixelSizes: dimensions, isScalable: declared.contains("any") || mediaType == "image/svg+xml" || url.pathExtension.lowercased() == "svg",
                     purpose: purpose)
    }
    private static func ranked(_ icons: [SiteIconCandidate], limit: Int) -> [SiteIconCandidate] {
        let maximum = min(16, max(0, limit))
        var seen = Set<URL>()
        return icons.enumerated().sorted { left, right in
            let lhs = rank(left.element), rhs = rank(right.element)
            return lhs == rhs ? left.offset < right.offset : lhs < rhs
        }.compactMap { _, icon in seen.insert(icon.url).inserted ? icon : nil }.prefix(maximum).map { $0 }
    }
    private static func rank(_ icon: SiteIconCandidate) -> (Int, Int, Int) {
        let purpose = icon.purpose == .any ? 0 : 1
        if icon.isScalable || icon.pixelSizes.contains(64) { return (purpose, 0, 0) }
        if let size = icon.pixelSizes.first(where: { $0 >= 64 }) { return (purpose, 1, size - 64) }
        if let size = icon.pixelSizes.last, size >= 32 { return (purpose, 2, 64 - size) }
        if icon.pixelSizes.isEmpty { return (purpose, 3, 0) }
        return (purpose, 4, 32 - (icon.pixelSizes.last ?? 0))
    }
    private static func acceptedURL(_ value: String, relativeTo base: URL) -> URL? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 2_048, base.scheme?.lowercased() == "https",
              let url = URL(string: value, relativeTo: base) else { return nil }
        return SiteIconURLPolicy.safeURL(url, relativeTo: base, allowDeclaredCDN: true)
    }
    private static func tokens(_ value: String) -> Set<String> { Set(value.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static func headContents(_ html: String) -> String {
        var text = String(html.prefix(512 * 1_024))
        // A commented tag, script string or inert template is not a document icon declaration.
        text = replacing(#"<!--[\s\S]*?(?:-->|$)"#, in: text)
        text = replacing(#"<(script|style|template)\b[^>]*>[\s\S]*?(?:</\1\s*>|$)"#, in: text)
        if let opening = text.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            if let body = text.range(of: #"<body\b"#, options: [.regularExpression, .caseInsensitive]), body.lowerBound < opening.lowerBound { return "" }
            text = String(text[opening.upperBound...])
        }
        if let ending = text.range(of: #"</head\s*>|<body\b"#, options: [.regularExpression, .caseInsensitive]) {
            text = String(text[..<ending.lowerBound])
        }
        return text
    }
    private static func replacing(_ pattern: String, in text: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        return expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
    private static func attributes(_ tag: String) -> [String: String] {
        guard let expression = try? NSRegularExpression(pattern: #"([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#) else { return [:] }
        let text = tag as NSString
        var result: [String: String] = [:]
        for match in expression.matches(in: tag, range: NSRange(location: 0, length: text.length)) {
            let name = text.substring(with: match.range(at: 1)).lowercased()
            guard result[name] == nil else { continue }
            for index in 2...4 where match.range(at: index).location != NSNotFound {
                result[name] = entities(text.substring(with: match.range(at: index)))
                break
            }
        }
        return result
    }
    private static func entities(_ value: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: #"&(?:#([0-9]{1,7});?|#[xX]([0-9a-fA-F]{1,6});?|(amp|AMP|quot|QUOT|apos|lt|LT|gt|GT);)"#) else { return value }
        let original = value as NSString
        let result = NSMutableString(string: value)
        for match in expression.matches(in: value, range: NSRange(location: 0, length: original.length)).reversed() {
            let replacement: String
            if match.range(at: 3).location != NSNotFound {
                replacement = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">"] [original.substring(with: match.range(at: 3)).lowercased()]!
            } else {
                let hexadecimal = match.range(at: 2).location != NSNotFound
                let digits = original.substring(with: match.range(at: hexadecimal ? 2 : 1))
                guard let number = UInt32(digits, radix: hexadecimal ? 16 : 10), number != 0,
                      let scalar = UnicodeScalar(number) else { continue }
                replacement = String(scalar)
            }
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }
}
