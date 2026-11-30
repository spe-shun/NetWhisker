import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DNSViewerCore

struct SiteIconLoaderTests {
    @Test func sameDomainSharesRequestAndSuccessfulPNGIsCached() async throws {
        let transport = IconFixtureTransport(mode: .image, image: try fixturePNG(), delay: .milliseconds(20))
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil)
        async let first = loader.icon(for: "EXAMPLE.COM.")
        async let second = loader.icon(for: "example.com")
        let results = try await [first, second]
        #expect(results[0] != nil)
        #expect(results[0] == results[1])
        _ = try await loader.icon(for: "example.com")
        #expect(await transport.calls == 1)
        #expect(await transport.urls.first?.absoluteString == "https://example.com/favicon.ico")
    }
    @Test func atMostTwoDifferentDomainsLoadTogether() async throws {
        let transport = IconFixtureTransport(mode: .image, image: try fixturePNG(), delay: .milliseconds(15))
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<8 { group.addTask { _ = try await loader.icon(for: "site\(i).example.com") } }
            try await group.waitForAll()
        }
        #expect(await transport.maximum == 2)
        #expect(await transport.calls == 8)
    }
    @Test func negativeCachePreventsRetriesForAnHourIncludingAcrossInstances() async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = IconTestClock()
        let transport = IconFixtureTransport(mode: .missing)
        let loader = SiteIconLoader(transport: transport, cacheDirectory: directory, now: { clock.date })
        #expect(try await loader.icon(for: "example.com") == nil)
        #expect(await transport.calls == 2)
        #expect(try await loader.icon(for: "example.com") == nil)
        let restored = SiteIconLoader(transport: transport, cacheDirectory: directory, now: { clock.date })
        #expect(try await restored.icon(for: "example.com") == nil)
        #expect(await transport.calls == 2)
        clock.advance(3_601)
        #expect(try await restored.icon(for: "example.com") == nil)
        #expect(await transport.calls == 4)
    }
    @Test func successfulDiskCacheExpiresAfterSevenDays() async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = IconTestClock()
        let transport = IconFixtureTransport(mode: .image, image: try fixturePNG())
        let loader = SiteIconLoader(transport: transport, cacheDirectory: directory, now: { clock.date })
        #expect(try await loader.icon(for: "example.com") != nil)
        let restored = SiteIconLoader(transport: transport, cacheDirectory: directory, now: { clock.date })
        #expect(try await restored.icon(for: "example.com") != nil)
        #expect(await transport.calls == 1)
        clock.advance(7 * 86_400 + 1)
        #expect(try await restored.icon(for: "example.com") != nil)
        #expect(await transport.calls == 2)
    }
    @Test func diskCacheCannotBypassThumbnailSizeLimit() async throws {
        let directory = testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = IconFixtureTransport(mode: .image, image: try fixturePNG())
        let loader = SiteIconLoader(transport: transport, cacheDirectory: directory)
        _ = try await loader.icon(for: "example.com")
        let cacheFile = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: cacheFile)) as? [String: Any])
        json["png"] = try fixturePNG(width: 2_049, height: 1).base64EncodedString()
        try JSONSerialization.data(withJSONObject: json).write(to: cacheFile)
        let restored = SiteIconLoader(transport: transport, cacheDirectory: directory)
        #expect(try await restored.icon(for: "example.com") != nil)
        #expect(await transport.calls == 2)
    }
    @Test func homepageFindsRelativeAndDeclaredHTTPSCDNIcons() async throws {
        let transport = IconFixtureTransport(mode: .html, image: try fixturePNG())
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil)
        #expect(try await loader.icon(for: "example.com") != nil)
        #expect(await transport.urls.map(\.absoluteString) == ["https://example.com/favicon.ico", "https://example.com/", "https://cdn.example.net/brand.png"])
        let urls = SiteIconLoader.iconURLs(in: #"<LINK REL='shortcut icon' HREF='/images/icon.png?x=1&amp;y=2'><link href='apple.png' rel='apple-touch-icon'>"#, baseURL: URL(string: "https://www.example.com/home/")!)
        #expect(urls.map(\.absoluteString) == ["https://www.example.com/images/icon.png?x=1&y=2", "https://www.example.com/home/apple.png"])
    }
    @Test func maliciousOrUnsupportedIconReferencesAreRejected() {
        let html = #"""
        <link rel="icon" href="file:///etc/passwd">
        <link rel="icon" href="data:image/png;base64,abcd">
        <link rel="icon" href="javascript:alert(1)">
        <link rel="icon" href="https://name:password@example.com/icon.png">
        <link rel="icon" href="https://127.0.0.1/icon.png">
        <link rel="icon" href="https://localhost.localdomain/icon.png">
        <link rel="icon" href="https://router.local/icon.png">
        <link rel="icon" href="http://cdn.example.net/icon.png">
        <link rel="icon" href="https://cdn.example.net:444/icon.png">
        <link rel="icon" type="image/svg+xml" href="/vector.svg">
        <link rel="stylesheet" href="/style.css">
        """#
        #expect(SiteIconLoader.iconURLs(in: html, baseURL: URL(string: "https://example.com")!).isEmpty)
    }
    @Test func allowsHTTPSCDNIconRedirectButKeepsHomepageRedirectSameSite() async throws {
        let valid = IconFixtureTransport(mode: .image, image: try fixturePNG(), finalURL: URL(string: "https://example.com/favicon.ico"))
        let accepted = SiteIconLoader(transport: valid, cacheDirectory: nil)
        #expect(try await accepted.icon(for: "www.example.com") != nil)
        let cdn = IconFixtureTransport(mode: .image, image: try fixturePNG(), finalURL: URL(string: "https://cdn.example.net/favicon.png"))
        let cdnLoader = SiteIconLoader(transport: cdn, cacheDirectory: nil)
        #expect(try await cdnLoader.icon(for: "www.example.com") != nil)
        let unrelatedPage = IconFixtureTransport(mode: .html, image: try fixturePNG(), finalURL: URL(string: "https://other.example.net/"))
        let rejected = SiteIconLoader(transport: unrelatedPage, cacheDirectory: nil)
        #expect(try await rejected.icon(for: "www.example.com") == nil)
        for url in ["http://cdn.example.net/icon.png", "https://user:password@cdn.example.net/icon.png", "https://127.0.0.1/icon.png", "https://cdn.example.net:444/icon.png"] {
            let unsafe = IconFixtureTransport(mode: .image, image: try fixturePNG(), finalURL: URL(string: url))
            #expect(try await SiteIconLoader(transport: unsafe, cacheDirectory: nil).icon(for: "example.com") == nil)
        }
    }
    @Test func enforcesDownloadLimitsEvenForInjectedTransport() async throws {
        let transport = IconFixtureTransport(mode: .oversize)
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil)
        #expect(try await loader.icon(for: "example.com") == nil)
        #expect(await transport.maximumBytes == [512 * 1_024, 256 * 1_024])
        _ = try await loader.icon(for: "example.com")
        #expect(await transport.calls == 2)
    }
    @Test func requestTimeoutCancelsTransportAndNegativelyCachesFailure() async throws {
        let transport = IconFixtureTransport(mode: .image, image: try fixturePNG(), delay: .seconds(10))
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil, requestTimeout: .milliseconds(10))
        let start = ContinuousClock.now
        #expect(try await loader.icon(for: "example.com") == nil)
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(await transport.cancellations == 2)
        _ = try await loader.icon(for: "example.com")
        #expect(await transport.calls == 2)
    }
    @Test func cancellingOneWaiterDoesNotCancelOtherWaiter() async throws {
        let transport = IconFixtureTransport(mode: .image, image: try fixturePNG(), delay: .milliseconds(60))
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil)
        let first = Task { try await loader.icon(for: "example.com") }
        let second = Task { try await loader.icon(for: "example.com") }
        try await Task.sleep(for: .milliseconds(15))
        first.cancel()
        do { _ = try await first.value; Issue.record("Expected cancellation") } catch is CancellationError {} catch { Issue.record("Unexpected cancellation error") }
        #expect(try await second.value != nil)
        #expect(await transport.calls == 1)
        #expect(await transport.cancellations == 0)
    }
    @Test func cancellingLastWaiterCancelsNetworkAndAllowsFreshRequest() async throws {
        let transport = IconFixtureTransport(mode: .image, image: try fixturePNG(), delay: .milliseconds(50))
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil)
        let first = Task { try await loader.icon(for: "example.com") }
        for _ in 0..<100 { if await transport.calls > 0 { break }; try await Task.sleep(for: .milliseconds(1)) }
        first.cancel()
        _ = try? await first.value
        #expect(try await loader.icon(for: "example.com") != nil)
        #expect(await transport.calls == 2)
        #expect(await transport.cancellations == 1)
    }
    @Test func invalidDomainsNeverRequestNetwork() async throws {
        let transport = IconFixtureTransport(mode: .missing)
        let loader = SiteIconLoader(transport: transport, cacheDirectory: nil)
        for domain in ["file:///etc/passwd", "example.com/path", "user@example.com", "127.0.0.1", ""] {
            #expect(try await loader.icon(for: domain) == nil)
        }
        #expect(await transport.calls == 0)
    }
    @Test func largeSourceIsScaledTo64PixelPNGAndHugeDimensionsAreRejected() throws {
        let png = try #require(SiteIconLoader.thumbnail(try fixturePNG(width: 512, height: 256)))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 64)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 32)
        #expect(SiteIconLoader.thumbnail(try fixturePNG(width: 2_049, height: 1)) == nil)
        #expect(SiteIconLoader.thumbnail(Data("not an image".utf8)) == nil)
    }
    @Test func choosesDetailedICOFrameInsteadOfFirst16PixelFrame() throws {
        // ICO directory entries can contain PNG payloads; this fixture uses real ImageIO sources.
        let sizes = [16, 32, 128, 64]
        let images = try sizes.map { try fixturePNG(width: $0, height: $0) }
        var ico = Data([0, 0, 1, 0, UInt8(images.count), 0])
        var offset = 6 + 16 * images.count
        func littleEndian(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> ($0 * 8)) & 255) } }
        for (size, data) in zip(sizes, images) {
            ico.append(contentsOf: [UInt8(size), UInt8(size), 0, 0, 1, 0, 32, 0])
            ico.append(contentsOf: littleEndian(data.count))
            ico.append(contentsOf: littleEndian(offset))
            offset += data.count
        }
        for data in images { ico.append(data) }
        let source = try #require(CGImageSourceCreateWithData(ico as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 4)
        let index = try #require(SiteIconLoader.thumbnailIndex(in: source))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 64)
        #expect(SiteIconLoader.thumbnail(ico) != nil)
    }
    private func testDirectory() -> URL {
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent(".build/site-icon-tests/\(UUID().uuidString)", isDirectory: true)
    }
    private func fixturePNG(width: Int = 32, height: Int = 32) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private actor IconFixtureTransport: SiteIconTransport {
    enum Mode: Sendable { case image, missing, html, oversize }
    let mode: Mode
    let image: Data
    let delay: Duration
    let finalURL: URL?
    private(set) var calls = 0
    private(set) var maximum = 0
    private(set) var cancellations = 0
    private(set) var urls: [URL] = []
    private(set) var maximumBytes: [Int] = []
    private var active = 0
    init(mode: Mode, image: Data = Data(), delay: Duration = .zero, finalURL: URL? = nil) {
        self.mode = mode; self.image = image; self.delay = delay; self.finalURL = finalURL
    }
    func fetch(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool) async throws -> SiteIconHTTPResponse {
        calls += 1; urls.append(url); self.maximumBytes.append(maximumBytes)
        active += 1; maximum = max(maximum, active)
        defer { active -= 1 }
        do { try await Task.sleep(for: delay) } catch { cancellations += 1; throw error }
        switch mode {
        case .image: return .init(status: 200, data: image, finalURL: finalURL)
        case .missing: return .init(status: 404, data: Data())
        case .oversize: return .init(status: 200, data: Data(repeating: 65, count: maximumBytes + 1))
        case .html:
            if url.path == "/favicon.ico" { return .init(status: 404, data: Data()) }
            if url.path == "/" { return .init(status: 200, data: Data(#"<link rel="icon" href="https://cdn.example.net/brand.png">"#.utf8), finalURL: finalURL) }
            return .init(status: 200, data: image)
        }
    }
}
private final class IconTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var date: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}
