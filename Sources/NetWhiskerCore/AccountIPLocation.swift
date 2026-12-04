import CryptoKit
import Foundation

public protocol AccountGeoHTTPClient: Sendable {
    func fetch(_ request: URLRequest) async throws -> GeoHTTPResponse
}

public final class URLSessionAccountGeoHTTPClient: NSObject, AccountGeoHTTPClient, URLSessionTaskDelegate, @unchecked Sendable {
    public override init() { super.init() }
    public func fetch(_ request: URLRequest) async throws -> GeoHTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, data.count <= 65_536 else { throw QueryFailure(NSLocalizedString("归属地服务响应无效", comment: "")) }
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
        return GeoHTTPResponse(status: response.statusCode, data: data, retryAfter: retryAfter)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Never forward account credentials to a redirected host.
        completionHandler(nil)
    }
}

/// Chooses the user's existing city-level provider, with optional country-only fallback.
/// Missing credentials use DB-IP. Unreadable account settings are reported to the user.
public struct SystemIPLocationService: IPLocating, Sendable {
    private let credentials: any LocationCredentialProviding
    private let proxycheck: AccountLocationService
    private let ipinfo: AccountLocationService
    private let unauthenticated: any IPLocating
    public init(credentials: any LocationCredentialProviding = LocationCredentialStore(), client: any AccountGeoHTTPClient = URLSessionAccountGeoHTTPClient(), defaults: UserDefaults? = .standard, unauthenticated: any IPLocating = DBIPLocationService(), now: @escaping @Sendable () -> Date = Date.init) {
        self.credentials = credentials
        let persistence = AccountLocationPersistence(defaults)
        proxycheck = AccountLocationService(provider: .proxycheck, client: client, persistence: persistence, now: now)
        ipinfo = AccountLocationService(provider: .ipinfo, client: client, persistence: persistence, now: now)
        self.unauthenticated = unauthenticated
    }
    public func locate(ip: String) async throws -> IPLocationResult {
        try Task.checkCancellation()
        guard let address = IPAddress(ip) else { return .init(text: NSLocalizedString("无效 IP 地址", comment: ""), status: .notPublic) }
        guard address.isPublic else { return .init(text: address.nonPublicReason ?? NSLocalizedString("非公网地址", comment: ""), status: .notPublic) }
        let primary: String?
        do { primary = try credentials.credential(for: .proxycheck) }
        catch { return .init(text: NSLocalizedString("proxycheck.io 凭据不可读取，请检查本机 IP 归属地凭据文件。", comment: ""), status: .failed) }
        var primaryResult: IPLocationResult?
        if let primary {
            let result = try await proxycheck.locate(ip: address.value, token: primary)
            if result.status == .available { return result }
            primaryResult = result
        }
        try Task.checkCancellation()
        let secondary: String?
        do { secondary = try credentials.credential(for: .ipinfo) }
        catch { return .init(text: NSLocalizedString("IPinfo Lite 凭据不可读取，请检查本机 IP 归属地凭据文件。", comment: ""), status: .failed) }
        if let secondary {
            let result = try await ipinfo.locate(ip: address.value, token: secondary)
            if result.status == .available || primaryResult == nil { return result }
            return .init(text: "\(primaryResult!.text)；\(result.text)", status: primaryResult!.status)
        }
        if let primaryResult { return primaryResult }
        return try await unauthenticated.locate(ip: address.value)
    }
}

/// Cache and limits are isolated by provider and credential hash, never by plaintext credentials.
// Foundation documents UserDefaults as thread-safe; one wrapper is shared across provider actors.
private final class AccountLocationPersistence: @unchecked Sendable {
    private let defaults: UserDefaults?
    init(_ defaults: UserDefaults?) { self.defaults = defaults }
    func data(forKey key: String) -> Data? { defaults?.data(forKey: key) }
    func set(_ data: Data, forKey key: String) { defaults?.set(data, forKey: key) }
}

private actor AccountLocationService {
    private struct Entry: Codable { let date: Date; let result: IPLocationResult }
    private struct Limit: Codable { let created: Date; let until: Date; let text: String }
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<IPLocationResult, Error>]
    }
    private let provider: LocationAccountProvider
    private let client: any AccountGeoHTTPClient
    private let persistence: AccountLocationPersistence
    private let now: @Sendable () -> Date
    private let cacheKey: String
    private let limitsKey: String
    private var cache: [String: Entry]
    private var limits: [String: Limit]
    private var flights: [String: Flight] = [:]
    init(provider: LocationAccountProvider, client: any AccountGeoHTTPClient, persistence: AccountLocationPersistence, now: @escaping @Sendable () -> Date) {
        self.provider = provider; self.client = client; self.persistence = persistence; self.now = now
        cacheKey = "NetWhisker.AccountLocation.\(provider.rawValue).cache.v1"
        limitsKey = "NetWhisker.AccountLocation.\(provider.rawValue).limits.v1"
        cache = persistence.data(forKey: cacheKey).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        limits = persistence.data(forKey: limitsKey).flatMap { try? JSONDecoder().decode([String: Limit].self, from: $0) } ?? [:]
    }
    func locate(ip: String, token: String) async throws -> IPLocationResult {
        try Task.checkCancellation()
        let scope = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        let key = scope + ":" + ip
        if let entry = cache[key], (0..<86_400).contains(now().timeIntervalSince(entry.date)) { return entry.result }
        if let result = limited(scope) { return result }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                if var flight = flights[key] { flight.waiters[waiterID] = continuation; flights[key] = flight; return }
                let id = UUID()
                let task = Task {
                    let result: Result<IPLocationResult, Error>
                    do { result = .success(try await self.request(ip: ip, token: token, scope: scope)) }
                    catch { result = .failure(error) }
                    self.complete(key: key, id: id, result: result)
                }
                flights[key] = Flight(id: id, task: task, waiters: [waiterID: continuation])
            }
        } onCancel: { Task { await self.cancel(key: key, waiterID: waiterID) } }
    }
    private func limited(_ scope: String) -> IPLocationResult? {
        guard let limit = limits[scope], now() >= limit.created, now() < min(limit.until, limit.created.addingTimeInterval(86_400)) else { return nil }
        return .init(text: limit.text, status: .rateLimited)
    }
    private func request(ip: String, token: String, scope: String) async throws -> IPLocationResult {
        if let result = limited(scope) { return result }
        var components = URLComponents()
        components.scheme = "https"
        components.host = provider == .proxycheck ? "proxycheck.io" : "api.ipinfo.io"
        components.path = provider == .proxycheck ? "/v3/\(ip)" : "/lite/\(ip)"
        if provider == .proxycheck { components.queryItems = [.init(name: "key", value: token), .init(name: "tag", value: "0")] }
        guard let url = components.url else { return .init(text: NSLocalizedString("归属地请求地址无效", comment: ""), status: .failed) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if provider == .ipinfo { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        do {
            let response = try await client.fetch(request)
            try Task.checkCancellation()
            let body = (try? JSONSerialization.jsonObject(with: response.data)) as? [String: Any]
            let nestedError = body?["error"] as? [String: Any]
            let rawError = [body?["message"], body?["error"], body?["reason"], body?["code"],
                            nestedError?["title"], nestedError?["message"], nestedError?["code"]]
                .compactMap { $0 as? String }.joined(separator: " ").lowercased()
            let rejected = !["ok", "warning"].contains(body?["status"] as? String ?? "")
            let credentialRejected = response.status == 401 || response.status == 403
            let mentionsKey = rawError.contains("key") || rawError.contains("token")
            let invalidKey = mentionsKey && ["invalid", "not valid", "revoked", "expired", "disabled", "blocked", "unauthorized"].contains(where: rawError.contains)
            let quotaReached = ["rate limit", "rate_limit", "quota", "daily limit", "query limit", "request limit", "limit exceeded", "exhausted", "too many requests"].contains(where: rawError.contains)
            let limited = response.status == 429 || (rejected && (quotaReached || (!credentialRejected && !invalidKey && rawError.contains("blocked"))))
            if limited {
                let text = String(format: NSLocalizedString("%1$@ 已限流，请稍后重试", comment: ""), "\(provider.displayName)")
                let created = now()
                limits[scope] = Limit(created: created, until: created.addingTimeInterval(max(60, min(response.retryAfter ?? 3_600, 86_400))), text: text)
                limits = limits.filter { now() < min($0.value.until, $0.value.created.addingTimeInterval(86_400)) }
                if let data = try? JSONEncoder().encode(limits) { persistence.set(data, forKey: limitsKey) }
                return .init(text: text, status: .rateLimited)
            }
            if credentialRejected || (rejected && invalidKey) {
                let detail = credentialRejected ? String(format: NSLocalizedString("拒绝请求（HTTP %1$@）", comment: ""), "\(response.status)") : NSLocalizedString("未接受此凭据", comment: "")
                return .init(text: String(format: NSLocalizedString("%1$@ %2$@，请在「设置 → IP 归属地」检查该服务的密钥和权限。", comment: ""), "\(provider.displayName)", "\(detail)"), status: .failed)
            }
            guard (200..<300).contains(response.status) else {
                return .init(text: String(format: NSLocalizedString("%1$@ 请求失败（HTTP %2$@）", comment: ""), "\(provider.displayName)", "\(response.status)"), status: .failed)
            }
            guard let body else { return invalidResponse() }
            let fields: [String?]
            if provider == .proxycheck {
                guard ["ok", "warning"].contains(body["status"] as? String ?? ""),
                      let record = body.first(where: { IPAddress($0.key)?.value == ip })?.value as? [String: Any],
                      let location = record["location"] as? [String: Any] else { return invalidResponse() }
                fields = [clean(location["country_name"], token: token) ?? clean(location["country"], token: token), clean(location["region_name"], token: token) ?? clean(location["region"], token: token), clean(location["city_name"], token: token) ?? clean(location["city"], token: token)]
            } else {
                guard let returned = body["ip"] as? String, IPAddress(returned)?.value == ip else { return invalidResponse() }
                fields = [clean(body["country"], token: token)]
            }
            var parts: [String] = []
            for part in fields.compactMap({ $0 }) where !parts.contains(part) { parts.append(part) }
            guard !parts.isEmpty else { return invalidResponse() }
            let suffix = provider == .ipinfo ? "（IPinfo Lite）" : ""
            return .init(text: parts.joined(separator: " · ") + suffix, status: .available)
        } catch {
            try Task.checkCancellation()
            // URL errors can include the authenticated URL. Never surface raw errors or URLs.
            let detail = (error as? URLError)?.code == .timedOut ? NSLocalizedString("查询超时", comment: "") : NSLocalizedString("查询失败", comment: "")
            return .init(text: "\(provider.displayName) \(detail)", status: .failed)
        }
    }
    private func clean(_ value: Any?, token: String) -> String? {
        guard let value = value as? String, value.count <= 300, !value.contains(token), !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    private func invalidResponse() -> IPLocationResult { .init(text: String(format: NSLocalizedString("%1$@ 未返回有效归属地", comment: ""), "\(provider.displayName)"), status: .failed) }
    private func complete(key: String, id: UUID, result: Result<IPLocationResult, Error>) {
        guard let flight = flights[key], flight.id == id else { return }
        flights[key] = nil
        if case .success(let value) = result, value.status == .available {
            cache = cache.filter { (0..<86_400).contains(now().timeIntervalSince($0.value.date)) }
            cache[key] = Entry(date: now(), result: value)
            if let data = try? JSONEncoder().encode(cache) { persistence.set(data, forKey: cacheKey) }
        }
        flight.waiters.values.forEach { $0.resume(with: result) }
    }
    private func cancel(key: String, waiterID: UUID) {
        guard var flight = flights[key], let continuation = flight.waiters.removeValue(forKey: waiterID) else { return }
        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty { flights[key] = nil; flight.task.cancel() } else { flights[key] = flight }
    }
}
