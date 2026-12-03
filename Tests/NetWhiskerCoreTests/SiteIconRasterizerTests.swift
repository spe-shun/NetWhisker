import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import NetWhiskerCore

struct SiteIconRasterizerTests {
    private func svg(_ body: String, attributes: String = #"width="128" height="64" viewBox="0 0 128 64""#) -> Data {
        Data("<svg xmlns=\"http://www.w3.org/2000/svg\" \(attributes)>\(body)</svg>".utf8)
    }

    private func dimensions(_ png: Data) throws -> (Int, Int) {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        #expect(CGImageSourceGetCount(source) == 1)
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (try #require(properties[kCGImagePropertyPixelWidth] as? Int),
                try #require(properties[kCGImagePropertyPixelHeight] as? Int))
    }

    @Test func rendersSVGWithInternalGradientAndPreservesAspectRatio() async throws {
        let input = svg(##"<defs><linearGradient id="g"><stop offset="0" stop-color="#f00"/><stop offset="1" stop-color="#00f"/></linearGradient></defs><path d="M0 0H128V64H0Z" fill="url(#g)"/>"##)
        let png = try #require(await SiteIconRasterizer.png(from: input))
        let (width, height) = try dimensions(png)
        #expect(width == 64 && height == 32)
        #expect(png.count <= 64 * 1_024)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
        #expect(pixels[3] > 0)
        #expect(pixels[0] != pixels[(width - 1) * 4])
    }

    @Test func acceptsInternalUseClipPathInlineStyleAndXMLDeclaration() async throws {
        let input = svg(##"<defs><path id="shape" d="M0 0H64V64H0Z"/><clipPath id="clip"><rect width="64" height="64"/></clipPath></defs><use href="#shape" style="fill:#07c;clip-path:url('#clip')"/>"##)
        let withDeclaration = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>".utf8) + input
        #expect(await SiteIconRasterizer.png(from: withDeclaration) != nil)
    }

    @Test func decodesWebPUsingNativeImageIO() async throws {
        // A self-contained 1×1 VP8 WebP; no network or external test assets.
        let webp = try #require(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
        let png = try #require(await SiteIconRasterizer.png(from: webp))
        let (width, height) = try dimensions(png)
        #expect(width == 1 && height == 1)
    }

    @Test(arguments: [
        #"<script>alert(1)</script>"#,
        #"<foreignObject width="10" height="10"><div>HTML</div></foreignObject>"#,
        #"<image href="https://example.com/image.png"/>"#,
        #"<use href="https://example.com/icon.svg#x"/>"#,
        #"<use href="//example.com/icon.svg#x"/>"#,
        #"<use href="data:image/svg+xml,anything"/>"#,
        #"<path d="M0 0H64V64Z" fill="url(https://example.com/paint.svg#g)"/>"#,
        #"<path d="M0 0H64V64Z" style="fill:url(file:///tmp/icon.svg#g)"/>"#,
        #"<path d="M0 0H64V64Z" style="fill:u\72l(https://example.com/icon.svg)"/>"#,
        #"<path d="M0 0H64V64Z" fill="u&#114;l(https://example.com/icon.svg)"/>"#,
        #"<path d="M0 0H64V64Z" onload="fetch('https://example.com')"/>"#,
        #"<style>@import url(https://example.com/style.css);</style>"#,
        #"<animate attributeName="x" values="0;100" dur="1s" repeatCount="indefinite"/>"#,
        ##"<use href="#missing"/>"##,
        #"<path id="same"/><path id="same"/>"#
    ])
    func rejectsActiveExternalOrAmbiguousSVG(_ body: String) async {
        #expect(await SiteIconRasterizer.png(from: svg(body)) == nil)
    }

    @Test(arguments: [
        #"<!DOCTYPE svg SYSTEM "https://example.com/svg.dtd">"#,
        #"<!DOCTYPE svg [<!ENTITY remote SYSTEM "file:///etc/passwd">]>"#,
        #"<!DOCTYPE svg [<!ENTITY a "123"><!ENTITY b "&a;&a;&a;">]>"#,
        #"<?xml-stylesheet href="https://example.com/style.css" type="text/css"?>"#
    ])
    func rejectsDocumentEntitiesAndStylesheetProcessingInstructions(_ prefix: String) async {
        #expect(await SiteIconRasterizer.png(from: Data(prefix.utf8) + svg("<rect width=\"20\" height=\"20\"/>")) == nil)
    }

    @Test func rejectsCyclicAndExponentiallyExpandedInternalReferences() async {
        let cycle = svg(##"<defs><g id="a"><use href="#b"/></g><g id="b"><use href="#a"/></g></defs><use href="#a"/>"##)
        #expect(await SiteIconRasterizer.png(from: cycle) == nil)
        var definitions = #"<path id="n0" d="M0 0H10V10Z"/>"#
        for level in 1...11 {
            definitions += "<g id=\"n\(level)\"><use href=\"#n\(level - 1)\"/><use href=\"#n\(level - 1)\"/></g>"
        }
        let expanded = svg("<defs>\(definitions)</defs><use href=\"#n11\"/>")
        #expect(await SiteIconRasterizer.png(from: expanded) == nil)
    }

    @Test func enforcesByteNodeDepthUseAndGeometryLimits() async {
        let fixtures = [
            Data(repeating: 65, count: 512 * 1_024 + 1),
            svg("<!--" + String(repeating: "x", count: 128 * 1_024) + "-->"),
            svg(String(repeating: "<rect width=\"1\" height=\"1\"/>", count: 513)),
            svg(String(repeating: "<g>", count: 25) + String(repeating: "</g>", count: 25)),
            svg("<defs><rect id=\"shape\" width=\"1\" height=\"1\"/></defs>" + String(repeating: "<use href=\"#shape\"/>", count: 33)),
            svg("<path d=\"M0 0L1e999 0\"/>"),
            svg("<rect width=\"10\" height=\"10\"/>", attributes: "width=\"999999\" height=\"64\""),
            svg("<path d=\"M" + String(repeating: "0 ", count: 9_000) + "\"/>")
        ]
        for fixture in fixtures { #expect(await SiteIconRasterizer.png(from: fixture) == nil) }
    }

    @Test func malformedDataAndCancelledWorkReturnNoImage() async {
        #expect(await SiteIconRasterizer.png(from: Data("not an image".utf8)) == nil)
        #expect(await SiteIconRasterizer.png(from: Data("<svg><path></svg>".utf8)) == nil)
        let task = Task {
            try? await Task.sleep(for: .milliseconds(50))
            return await SiteIconRasterizer.png(from: svg("<rect width=\"20\" height=\"20\"/>"))
        }
        task.cancel()
        #expect(await task.value == nil)
    }
}
