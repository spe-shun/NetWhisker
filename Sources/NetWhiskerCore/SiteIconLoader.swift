import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public protocol SiteIconLoading: Sendable {
    func icon(for domain: String) async throws -> Data?
    func cachedIcon(for domain: String) async -> Data?
    func refreshIcon(for domain: String) async throws -> Data?
}
public struct SiteIconHTTPResponse: Sendable {
    public let status: Int
    public let data: Data
    public let finalURL: URL?
    public init(status: Int, data: Data, finalURL: URL? = nil) {
        self.status = status; self.data = data; self.finalURL = finalURL
    }
}
public protocol SiteIconTransport: Sendable {
    func fetch(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool) async throws -> SiteIconHTTPResponse
    func fetchHTML(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool) async throws -> SiteIconHTTPResponse
}
public extension SiteIconTransport {
    func fetchHTML(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool) async throws -> SiteIconHTTPResponse {
        try await fetch(url, maximumBytes: maximumBytes, allowsCDNRedirects: allowsCDNRedirects)
    }
}

/// No shared cookies, saved credentials, URL cache or authentication prompts.
public struct URLSessionSiteIconTransport: SiteIconTransport {
    public init() {}
    public func fetch(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool) async throws -> SiteIconHTTPResponse {
        try await fetch(url, maximumBytes: maximumBytes, allowsCDNRedirects: allowsCDNRedirects, permitsPrefix: false)
    }
    public func fetchHTML(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool) async throws -> SiteIconHTTPResponse {
        try await fetch(url, maximumBytes: maximumBytes, allowsCDNRedirects: allowsCDNRedirects, permitsPrefix: true)
    }
    private func fetch(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool, permitsPrefix: Bool) async throws -> SiteIconHTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 6
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: SiteIconRequestDelegate(origin: url, allowsCDNRedirects: allowsCDNRedirects), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw SiteIconFailure.invalidResponse }
        guard permitsPrefix || response.expectedContentLength <= maximumBytes else { throw SiteIconFailure.tooLarge }
        guard (200..<300).contains(response.statusCode) else {
            return SiteIconHTTPResponse(status: response.statusCode, data: Data(), finalURL: response.url)
        }
        var data = Data()
        data.reserveCapacity(min(maximumBytes, 16_384))
        for try await byte in bytes {
            if data.count == maximumBytes {
                if permitsPrefix { break }
                throw SiteIconFailure.tooLarge
            }
            data.append(byte)
        }
        return SiteIconHTTPResponse(status: response.statusCode, data: data, finalURL: response.url)
    }
}

private enum SiteIconFailure: Error { case invalidResponse, tooLarge, timedOut }

private final class SiteIconRequestDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let origin: URL
    private let allowsCDNRedirects: Bool
    // URLSession's default delegate operation queue is serial.
    private var redirects = 0
    init(origin: URL, allowsCDNRedirects: Bool) { self.origin = origin; self.allowsCDNRedirects = allowsCDNRedirects }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 3, let url = request.url,
              let safe = SiteIconURLPolicy.safeURL(url, relativeTo: origin, allowDeclaredCDN: allowsCDNRedirects) else {
            completionHandler(nil); return
        }
        var clean = URLRequest(url: safe, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        clean.httpShouldHandleCookies = false
        completionHandler(clean)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

enum SiteIconURLPolicy {
    static func safeURL(_ url: URL, relativeTo origin: URL, allowDeclaredCDN: Bool) -> URL? {
        guard var components = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host?.lowercased(), let originHost = origin.host?.lowercased(),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == (scheme == "https" ? 443 : 80) else { return nil }
        let stripWWW: (String) -> String = { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        let sameSite = stripWWW(host) == stripWWW(originHost)
        if !sameSite {
            // A declared or site-redirected HTTPS image may use a CDN. Reject local destinations.
            guard allowDeclaredCDN, scheme == "https", host.contains("."), IPAddress(host) == nil,
                  !["localhost", "local", "internal", "localhost.localdomain"].contains(host),
                  !host.hasSuffix(".localhost"), !host.hasSuffix(".local"), !host.hasSuffix(".internal"),
                  (try? DomainValidation.normalize(host)) != nil else { return nil }
        }
        // Initial requests are HTTPS; redirects must not silently downgrade them.
        if origin.scheme == "https", scheme != "https" { return nil }
        components.fragment = nil
        return components.url
    }
}

/// Separate from manual DNS/IP-location queries. At most two domain lookups run concurrently.
public actor SiteIconLoader: SiteIconLoading {
    public static let shared = SiteIconLoader(legacyCacheDirectory: legacyCacheDirectory)
    public static let defaultCacheDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("com.speshun.netwhisker/site-icons", isDirectory: true)
    public static let legacyCacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("com.speshun.netwhisker/site-icons", isDirectory: true)
    private struct CacheEntry: Codable { let domain: String; let date: Date; let png: Data? }
    private struct Flight {
        let id: UUID
        var waiters: [UUID: CheckedContinuation<Data?, Error>]
        var task: Task<Void, Never>?
    }
    private let transport: any SiteIconTransport
    private let cacheDirectory: URL?
    private let legacyCacheDirectory: URL?
    private let now: @Sendable () -> Date
    private let requestTimeout: Duration
    private let acquisitionTimeout: Duration
    private var memory: [String: CacheEntry] = [:]
    private var flights: [String: Flight] = [:]
    private var pending: [String] = []
    private var running = Set<UUID>()

    public init(transport: any SiteIconTransport = URLSessionSiteIconTransport(), cacheDirectory: URL? = SiteIconLoader.defaultCacheDirectory, legacyCacheDirectory: URL? = nil, requestTimeout: Duration = .seconds(5), acquisitionTimeout: Duration = .seconds(20), now: @escaping @Sendable () -> Date = Date.init) {
        self.transport = transport; self.cacheDirectory = cacheDirectory; self.legacyCacheDirectory = legacyCacheDirectory
        self.requestTimeout = requestTimeout; self.acquisitionTimeout = acquisitionTimeout; self.now = now
    }
    /// This path is used at launch and never starts an HTTP request, including cache misses.
    public func cachedIcon(for domain: String) async -> Data? {
        guard let domain = try? DomainValidation.normalize(domain) else { return nil }
        return cache(domain)?.png
    }
    public func refreshIcon(for domain: String) async throws -> Data? {
        try Task.checkCancellation()
        guard let domain = try? DomainValidation.normalize(domain) else { return nil }
        return try await request(domain, useCache: false)
    }
    public func icon(for domain: String) async throws -> Data? {
        try Task.checkCancellation()
        guard let domain = try? DomainValidation.normalize(domain) else { return nil }
        return try await request(domain, useCache: true)
    }
    private func request(_ domain: String, useCache: Bool) async throws -> Data? {
        if useCache, flights[domain] == nil, let cached = cache(domain) { return cached.png }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                if var flight = flights[domain] {
                    flight.waiters[waiterID] = continuation; flights[domain] = flight
                } else {
                    // Mark the attempt durably before networking. Opening the app later
                    // must not retry an interrupted acquisition.
                    save(CacheEntry(domain: domain, date: now(), png: nil))
                    flights[domain] = Flight(id: UUID(), waiters: [waiterID: continuation], task: nil)
                    pending.append(domain)
                }
                pump()
            }
        } onCancel: { Task { await self.cancel(domain, waiterID: waiterID) } }
    }
    private func pump() {
        while running.count < 2, !pending.isEmpty {
            let domain = pending.removeFirst()
            guard var flight = flights[domain], flight.task == nil else { continue }
            let id = flight.id
            running.insert(id)
            flight.task = Task {
                let result: Result<Data?, Error>
                do { result = .success(try await self.load(domain)) }
                catch { result = .failure(error) }
                self.complete(domain, id: id, result: result)
            }
            flights[domain] = flight
        }
    }
    private func load(_ domain: String) async throws -> Data? {
        do {
            return try await withThrowingTaskGroup(of: Data?.self) { group in
                group.addTask { try await self.discover(domain) }
                group.addTask { try await Task.sleep(for: self.acquisitionTimeout); throw SiteIconFailure.timedOut }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
    private func discover(_ domain: String) async throws -> Data? {
        let homepage = URL(string: "https://\(domain)/")!
        let direct = homepage.appendingPathComponent("favicon.ico")
        var requests = 1
        var tried: Set<URL> = [direct, homepage]
        if let response = try await fetch(direct, maximumBytes: 512 * 1_024),
           let png = await SiteIconRasterizer.png(from: response.data) { return png }
        requests += 1
        let response = try await fetch(homepage, maximumBytes: 512 * 1_024, allowsCDNRedirects: false, permitsPrefix: true)
        let base = response?.finalURL ?? homepage
        let html = response.flatMap { String(data: $0.data, encoding: .utf8) ?? String(data: $0.data, encoding: .isoLatin1) } ?? ""
        let discovery = SiteIconDiscovery.html(html, baseURL: base)
        for candidate in discovery.icons.filter({ !tried.contains($0.url) }).prefix(3) {
            requests += 1; tried.insert(candidate.url)
            if let image = try await fetch(candidate.url, maximumBytes: 512 * 1_024),
               let png = await SiteIconRasterizer.png(from: image.data) { return png }
        }
        if let manifest = discovery.manifests.first, !tried.contains(manifest), requests < 7 {
            requests += 1; tried.insert(manifest)
            if let response = try await fetch(manifest, maximumBytes: 128 * 1_024) {
                for candidate in SiteIconDiscovery.manifest(response.data, baseURL: response.finalURL ?? manifest).prefix(2)
                where requests < 8 && !tried.contains(candidate.url) {
                    requests += 1; tried.insert(candidate.url)
                    if let image = try await fetch(candidate.url, maximumBytes: 512 * 1_024),
                       let png = await SiteIconRasterizer.png(from: image.data) { return png }
                }
            }
        }
        var fallback = ["apple-touch-icon.png", "favicon.png", "favicon.svg"].map { homepage.appendingPathComponent($0) }
        if domain.hasPrefix("www.") {
            fallback.append(URL(string: "https://\(domain.dropFirst(4))/favicon.ico")!)
        } else if domain.split(separator: ".").count == 2 {
            fallback.append(URL(string: "https://www.\(domain)/favicon.ico")!)
        }
        for url in fallback where requests < 8 && !tried.contains(url) {
            requests += 1; tried.insert(url)
            if let image = try await fetch(url, maximumBytes: 512 * 1_024),
               let png = await SiteIconRasterizer.png(from: image.data) { return png }
        }
        return nil
    }
    private func fetch(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool = true, permitsPrefix: Bool = false) async throws -> SiteIconHTTPResponse? {
        try Task.checkCancellation()
        do {
            let response = try await withThrowingTaskGroup(of: SiteIconHTTPResponse.self) { group in
                group.addTask {
                    if permitsPrefix { return try await self.transport.fetchHTML(url, maximumBytes: maximumBytes, allowsCDNRedirects: allowsCDNRedirects) }
                    return try await self.transport.fetch(url, maximumBytes: maximumBytes, allowsCDNRedirects: allowsCDNRedirects)
                }
                group.addTask { try await Task.sleep(for: self.requestTimeout); throw SiteIconFailure.timedOut }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            guard (200..<300).contains(response.status), response.data.count <= maximumBytes else { return nil }
            if let finalURL = response.finalURL,
               SiteIconURLPolicy.safeURL(finalURL, relativeTo: url, allowDeclaredCDN: allowsCDNRedirects) == nil { return nil }
            return response
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
    private func complete(_ domain: String, id: UUID, result: Result<Data?, Error>) {
        running.remove(id)
        defer { pump() }
        guard let flight = flights[domain], flight.id == id else { return }
        flights[domain] = nil
        if case .success(let png) = result {
            save(CacheEntry(domain: domain, date: now(), png: png))
        }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }
    private func cancel(_ domain: String, waiterID: UUID) {
        guard var flight = flights[domain], let waiter = flight.waiters.removeValue(forKey: waiterID) else { return }
        waiter.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            flights[domain] = nil
            pending.removeAll { $0 == domain }
            flight.task?.cancel()
        } else { flights[domain] = flight }
    }
    private func cache(_ domain: String) -> CacheEntry? {
        if let entry = memory[domain] { return entry }
        if let file = cacheURL(domain), let entry = readEntry(domain, from: file) {
            memory[domain] = entry
            return entry
        }
        // Migrate old on-disk artwork without fetching any website on upgrade.
        if let directory = legacyCacheDirectory, let file = cacheURL(domain, directory: directory),
           let entry = readEntry(domain, from: file) {
            save(entry)
            return entry
        }
        return nil
    }
    private func readEntry(_ domain: String, from file: URL) -> CacheEntry? {
        if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 128 * 1_024,
           let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(CacheEntry.self, from: data), entry.domain == domain,
           entry.png.map(Self.isCachedThumbnail) ?? true {
            return entry
        }
        return nil
    }
    private func save(_ entry: CacheEntry) {
        memory[entry.domain] = entry
        if let file = cacheURL(entry.domain), let data = try? JSONEncoder().encode(entry) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
    private static func isCachedThumbnail(_ data: Data) -> Bool {
        guard data.count <= 64 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetType(source) as String? == UTType.png.identifier, CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...64).contains(width) && (1...64).contains(height)
    }
    private func cacheURL(_ domain: String, directory: URL? = nil) -> URL? {
        let name = SHA256.hash(data: Data(domain.utf8)).map { String(format: "%02x", $0) }.joined()
        return (directory ?? cacheDirectory)?.appendingPathComponent(name + ".json")
    }

    static func iconURLs(in html: String, baseURL: URL) -> [URL] {
        SiteIconDiscovery.html(html, baseURL: baseURL).icons.map(\.url)
    }
    static func thumbnailIndex(in source: CGImageSource) -> Int? {
        let count = CGImageSourceGetCount(source)
        guard (1...32).contains(count) else { return nil }
        let candidates = (0..<count).compactMap { index -> (index: Int, size: Int)? in
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  (1...2_048).contains(width), (1...2_048).contains(height) else { return nil }
            return (index, max(width, height))
        }
        // ICO commonly begins with 16px. Prefer the smallest sufficiently detailed frame.
        return candidates.filter { $0.size >= 64 }.min { $0.size < $1.size }?.index
            ?? candidates.max { $0.size < $1.size }?.index
    }
    static func thumbnail(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= 512 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let index = thumbnailIndex(in: source),
              let image = CGImageSourceCreateThumbnailAtIndex(source, index, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 64, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), output.length <= 64 * 1_024 else { return nil }
        return output as Data
    }
}
