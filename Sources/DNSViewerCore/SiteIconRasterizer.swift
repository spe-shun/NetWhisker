import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One-shot native image decoding. The worker serializes short, bounded decoding jobs
/// away from the main actor; it does not own a web view, network session or timer.
public enum SiteIconRasterizer {
    private static let worker = IconRasterizationWorker()

    public static func png(from data: Data) async -> Data? {
        guard !Task.isCancelled, !data.isEmpty, data.count <= 512 * 1_024 else { return nil }
        let result = await worker.png(from: data)
        return Task.isCancelled ? nil : result
    }
}

private actor IconRasterizationWorker {
    func png(from data: Data) -> Data? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            if let text = String(data: data, encoding: .utf8),
               text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))).hasPrefix("<") {
                guard SafeIconSVG.accepts(data, text: text) else { return nil }
                return rasterizeSVG(data)
            }
            // ImageIO handles WebP, PNG, JPEG, GIF and the existing bounded ICO frame selection.
            return SiteIconLoader.thumbnail(data)
        }
    }

    private func rasterizeSVG(_ data: Data) -> Data? {
        guard let image = NSImage(data: data), image.isValid,
              image.size.width.isFinite, image.size.height.isFinite,
              image.size.width > 0, image.size.height > 0,
              image.size.width <= 2_048, image.size.height <= 2_048 else { return nil }
        let scale = 64 / max(image.size.width, image.size.height)
        let width = min(64, max(1, Int(ceil(image.size.width * scale))))
        let height = min(64, max(1, Int(ceil(image.size.height * scale))))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height), from: .zero,
                   operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = bitmap.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, rendered, nil)
        guard CGImageDestinationFinalize(destination), output.length <= 64 * 1_024 else { return nil }
        return output as Data
    }
}

/// A deliberately small, static SVG subset. Rejecting unsupported input is preferable
/// to letting a favicon load external resources or construct an expensive render tree.
private final class SafeIconSVG: NSObject, XMLParserDelegate {
    private struct Node {
        var children: [Int] = []
        var references: [String] = []
    }
    private static let svgNamespace = "http://www.w3.org/2000/svg"
    private static let xlinkNamespace = "http://www.w3.org/1999/xlink"
    private static let elements: Set<String> = ["svg", "g", "defs", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon",
        "linearGradient", "radialGradient", "stop", "clipPath", "mask", "use", "symbol", "title", "desc"]
    private static let attributes: Set<String> = ["id", "class", "version", "viewBox", "preserveAspectRatio", "width", "height",
        "x", "y", "x1", "x2", "y1", "y2", "cx", "cy", "r", "rx", "ry", "fx", "fy", "fr", "d", "points", "transform",
        "fill", "fill-rule", "fill-opacity", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit",
        "stroke-dasharray", "stroke-dashoffset", "stroke-opacity", "opacity", "color", "style", "vector-effect",
        "gradientTransform", "gradientUnits", "spreadMethod", "offset", "stop-color", "stop-opacity", "clip-path", "clip-rule",
        "clipPathUnits", "mask", "maskUnits", "maskContentUnits", "href", "xlink:href", "xml:space", "role", "focusable", "aria-hidden", "aria-label"]
    private static let styleProperties: Set<String> = ["fill", "fill-rule", "fill-opacity", "stroke", "stroke-width", "stroke-linecap",
        "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "stroke-opacity", "opacity", "color",
        "stop-color", "stop-opacity", "clip-path", "clip-rule", "mask", "vector-effect"]
    private static let geometryAttributes: Set<String> = ["viewBox", "width", "height", "x", "y", "x1", "x2", "y1", "y2", "cx", "cy",
        "r", "rx", "ry", "fx", "fy", "fr", "d", "points", "transform", "gradientTransform", "stroke-width", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset"]
    private static let identifier = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_.-]{0,127}$"#)
    private static let numbers = try! NSRegularExpression(pattern: #"[+-]?(?:\d*\.\d+|\d+\.?\d*)(?:[eE][+-]?\d+)?"#)
    private static let urlFunction = try! NSRegularExpression(pattern: #"url\s*\(([^)]*)\)"#, options: .caseInsensitive)

    private var nodes: [Node] = []
    private var stack: [(index: Int, element: String)] = []
    private var identifiers: [String: Int] = [:]
    private var rejected = false
    private var useCount = 0
    private var referenceCount = 0
    private var numericCount = 0
    private var textCount = 0

    static func accepts(_ data: Data, text: String) -> Bool {
        guard data.count <= 128 * 1_024 else { return false }
        let lower = text.lowercased()
        guard !lower.contains("<!doctype"), !lower.contains("<!entity") else { return false }
        let validator = SafeIconSVG()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = validator
        guard parser.parse(), !validator.rejected, validator.stack.isEmpty, !validator.nodes.isEmpty else { return false }
        return validator.referencesAreBounded()
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        if ![Self.svgNamespace, Self.xlinkNamespace, "http://www.w3.org/XML/1998/namespace"].contains(namespaceURI) { reject(parser) }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        guard !rejected, Self.elements.contains(elementName),
              namespaceURI == nil || namespaceURI == "" || namespaceURI == Self.svgNamespace,
              nodes.count < 512, stack.count < 24, attributeDict.count <= 32,
              !nodes.isEmpty || elementName == "svg" else { reject(parser); return }
        let index = nodes.count
        nodes.append(Node())
        if let parent = stack.last?.index { nodes[parent].children.append(index) }
        stack.append((index, elementName))
        if elementName == "use" {
            useCount += 1
            guard useCount <= 32 else { reject(parser); return }
        }
        for (name, value) in attributeDict {
            guard Self.attributes.contains(name), value.utf8.count <= 16_384 else { reject(parser); return }
            if name == "id" {
                guard validIdentifier(value), identifiers[value] == nil else { reject(parser); return }
                identifiers[value] = index
            }
            if name == "href" || name == "xlink:href" {
                guard value.hasPrefix("#"), validIdentifier(String(value.dropFirst())) else { reject(parser); return }
                nodes[index].references.append(String(value.dropFirst()))
                referenceCount += 1
            } else if name == "style" {
                guard validateStyle(value, node: index) else { reject(parser); return }
            } else if !validateValue(value, node: index) { reject(parser); return }
            if Self.geometryAttributes.contains(name), !validateNumbers(value) { reject(parser); return }
            guard referenceCount <= 128 else { reject(parser); return }
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !rejected else { return }
        textCount += string.utf8.count
        guard textCount <= 8_192,
              ["title", "desc"].contains(stack.last?.element ?? "") || string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            reject(parser); return
        }
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let text = String(data: CDATABlock, encoding: .utf8) else { reject(parser); return }
        self.parser(parser, foundCharacters: text)
    }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { reject(parser) }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { reject(parser); return nil }
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { rejected = true }

    private func reject(_ parser: XMLParser) { rejected = true; parser.abortParsing() }
    private func validIdentifier(_ value: String) -> Bool {
        Self.identifier.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
    private func validateStyle(_ style: String, node: Int) -> Bool {
        for declaration in style.split(separator: ";") {
            guard let colon = declaration.firstIndex(of: ":") else { return false }
            let property = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.styleProperties.contains(property), validateValue(value, node: node) else { return false }
            if Self.geometryAttributes.contains(property), !validateNumbers(value) { return false }
        }
        return true
    }
    private func validateValue(_ value: String, node: Int) -> Bool {
        let lower = value.lowercased()
        guard !lower.contains("\\"), !lower.contains("@"), !lower.contains("/*"), !lower.contains("*/"),
              !lower.contains("://"), !lower.contains("//"), !lower.contains("data:"), !lower.contains("file:"),
              !lower.contains("javascript:"), !lower.contains("var(") else { return false }
        let text = value as NSString
        let range = NSRange(location: 0, length: text.length)
        let matches = Self.urlFunction.matches(in: value, range: range)
        for match in matches {
            let reference = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard reference.hasPrefix("#"), validIdentifier(String(reference.dropFirst())) else { return false }
            nodes[node].references.append(String(reference.dropFirst()))
            referenceCount += 1
        }
        // Reject malformed URL syntax too; never leave an unexamined resource reference.
        let remainder = Self.urlFunction.stringByReplacingMatches(in: value, range: range, withTemplate: "")
        return !remainder.lowercased().contains("url")
    }
    private func validateNumbers(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        let matches = Self.numbers.matches(in: value, range: range)
        numericCount += matches.count
        guard numericCount <= 8_192 else { return false }
        let text = value as NSString
        return matches.allSatisfy { match in
            guard let number = Double(text.substring(with: match.range)) else { return false }
            return number.isFinite && abs(number) <= 1_000_000
        }
    }
    private func referencesAreBounded() -> Bool {
        var visiting = Set<Int>()
        var costs: [Int: Int] = [:]
        func cost(_ index: Int, depth: Int) -> Int? {
            guard depth <= 32, !visiting.contains(index) else { return nil }
            if let cached = costs[index] { return cached }
            visiting.insert(index)
            defer { visiting.remove(index) }
            var total = 1
            let references = nodes[index].references.compactMap { identifiers[$0] }
            guard references.count == nodes[index].references.count else { return nil }
            for child in nodes[index].children + references {
                guard let childCost = cost(child, depth: depth + 1) else { return nil }
                total += childCost
                guard total <= 2_048 else { return nil }
            }
            costs[index] = total
            return total
        }
        return cost(0, depth: 0) != nil
    }
}
