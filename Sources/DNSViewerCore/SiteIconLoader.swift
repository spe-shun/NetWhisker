import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public protocol SiteIconLoading: Sendable {
    func icon(for domain: String) async throws -> Data?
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
}

/// No shared cookies, saved credentials, URL cache or authentication prompts.
public struct URLSessionSiteIconTransport: SiteIconTransport {
    public init() {}
    public func fetch(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool) async throws -> SiteIconHTTPResponse {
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
        guard response.expectedContentLength <= maximumBytes else { throw SiteIconFailure.tooLarge }
        guard (200..<300).contains(response.statusCode) else {
            return SiteIconHTTPResponse(status: response.statusCode, data: Data(), finalURL: response.url)
        }
        var data = Data()
        data.reserveCapacity(min(maximumBytes, 16_384))
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw SiteIconFailure.tooLarge }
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

private enum SiteIconURLPolicy {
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
    public static let shared = SiteIconLoader()
    public static let defaultCacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("com.speshun.dns-viewer/site-icons", isDirectory: true)
    private struct CacheEntry: Codable { let domain: String; let date: Date; let png: Data? }
    private struct Flight {
        let id: UUID
        var waiters: [UUID: CheckedContinuation<Data?, Error>]
        var task: Task<Void, Never>?
    }
    private let transport: any SiteIconTransport
    private let cacheDirectory: URL?
    private let now: @Sendable () -> Date
    private let requestTimeout: Duration
    private var memory: [String: CacheEntry] = [:]
    private var flights: [String: Flight] = [:]
    private var pending: [String] = []
    private var running = Set<UUID>()

    public init(transport: any SiteIconTransport = URLSessionSiteIconTransport(), cacheDirectory: URL? = SiteIconLoader.defaultCacheDirectory, requestTimeout: Duration = .seconds(5), now: @escaping @Sendable () -> Date = Date.init) {
        self.transport = transport; self.cacheDirectory = cacheDirectory; self.requestTimeout = requestTimeout; self.now = now
    }
    public func icon(for domain: String) async throws -> Data? {
        try Task.checkCancellation()
        guard let domain = try? DomainValidation.normalize(domain) else { return nil }
        if let cached = cache(domain) { return cached.png }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                if var flight = flights[domain] {
                    flight.waiters[waiterID] = continuation; flights[domain] = flight
                } else {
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
        let homepage = URL(string: "https://\(domain)/")!
        let direct = homepage.appendingPathComponent("favicon.ico")
        if let response = try await fetch(direct, maximumBytes: 512 * 1_024), let png = Self.thumbnail(response.data) { return png }
        guard let response = try await fetch(homepage, maximumBytes: 256 * 1_024, allowsCDNRedirects: false),
              let html = String(data: response.data, encoding: .utf8) else { return nil }
        let base = response.finalURL ?? homepage
        for candidate in Self.iconURLs(in: html, baseURL: base).filter({ $0 != direct }).prefix(2) {
            try Task.checkCancellation()
            if let image = try await fetch(candidate, maximumBytes: 512 * 1_024), let png = Self.thumbnail(image.data) { return png }
        }
        return nil
    }
    private func fetch(_ url: URL, maximumBytes: Int, allowsCDNRedirects: Bool = true) async throws -> SiteIconHTTPResponse? {
        try Task.checkCancellation()
        do {
            let response = try await withThrowingTaskGroup(of: SiteIconHTTPResponse.self) { group in
                group.addTask { try await self.transport.fetch(url, maximumBytes: maximumBytes, allowsCDNRedirects: allowsCDNRedirects) }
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
            let entry = CacheEntry(domain: domain, date: now(), png: png)
            memory[domain] = entry
            if let file = cacheURL(domain), let data = try? JSONEncoder().encode(entry) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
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
        var entry = memory[domain]
        if entry == nil, let file = cacheURL(domain),
           let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 128 * 1_024,
           let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(CacheEntry.self, from: data), stored.domain == domain {
            entry = stored
        }
        guard let entry, now() >= entry.date,
              now().timeIntervalSince(entry.date) < (entry.png == nil ? 3_600 : 7 * 86_400) else { memory[domain] = nil; return nil }
        if let png = entry.png, !Self.isCachedThumbnail(png) { memory[domain] = nil; return nil }
        memory[domain] = entry
        return entry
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
    private func cacheURL(_ domain: String) -> URL? {
        let name = SHA256.hash(data: Data(domain.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheDirectory?.appendingPathComponent(name + ".json")
    }

    static func iconURLs(in html: String, baseURL: URL) -> [URL] {
        guard let links = try? NSRegularExpression(pattern: "<link\\b[^>]{0,4096}>", options: .caseInsensitive),
              let attributes = try? NSRegularExpression(pattern: #"([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#, options: .caseInsensitive) else { return [] }
        let text = html as NSString
        var found: [URL] = []
        for match in links.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            let tag = text.substring(with: match.range) as NSString
            var values: [String: String] = [:]
            for attribute in attributes.matches(in: tag as String, range: NSRange(location: 0, length: tag.length)) {
                let key = tag.substring(with: attribute.range(at: 1)).lowercased()
                for index in 2...4 where attribute.range(at: index).location != NSNotFound {
                    values[key] = tag.substring(with: attribute.range(at: index)); break
                }
            }
            let relationships = (values["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
            guard relationships.contains(where: { ["icon", "apple-touch-icon", "apple-touch-icon-precomposed"].contains(String($0)) }),
                  values["type"]?.lowercased() != "image/svg+xml", let href = values["href"], href.count <= 2_048,
                  let raw = URL(string: href.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: baseURL),
                  let url = SiteIconURLPolicy.safeURL(raw, relativeTo: baseURL, allowDeclaredCDN: true), !found.contains(url) else { continue }
            found.append(url)
            if found.count == 4 { break }
        }
        return found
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
