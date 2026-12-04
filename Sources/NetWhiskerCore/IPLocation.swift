import Foundation

public struct GeoHTTPResponse: Sendable {
    public let status: Int
    public let data: Data
    public let retryAfter: TimeInterval?
    public init(status: Int, data: Data, retryAfter: TimeInterval? = nil) {
        self.status = status; self.data = data; self.retryAfter = retryAfter
    }
}
public protocol GeoHTTPClient: Sendable { func fetch(_ url: URL) async throws -> GeoHTTPResponse }
public struct URLSessionGeoHTTPClient: GeoHTTPClient {
    private let session: URLSession
    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config)
    }
    public func fetch(_ url: URL) async throws -> GeoHTTPResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw QueryFailure(NSLocalizedString("IP 归属地服务返回无效响应", comment: "")) }
        return GeoHTTPResponse(status: http.statusCode, data: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
    }
}

/// One flight per IP with individually cancellable waiters. The last waiter cancels the URL request.
public actor DBIPLocationService: IPLocating {
    private struct Entry: Codable { let date: Date; let result: IPLocationResult }
    private struct RateLimitEntry: Codable { let created: Date; let until: Date; let text: String }
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<IPLocationResult, Error>]
    }
    private struct Payload: Decodable {
        let ipAddress: String?
        let countryName: String?
        let stateProv: String?
        let city: String?
        let errorCode: String?
        let error: String?
    }
    private let client: any GeoHTTPClient
    private let defaults: UserDefaults?
    private let now: @Sendable () -> Date
    private let cacheKey = "NetWhisker.IPLocationCache.v1"
    private let rateLimitKey = "NetWhisker.IPLocationRateLimit.v1"
    private var cache: [String: Entry]
    private var flights: [String: Flight] = [:]
    private var rateLimitedUntil: Date?
    private var rateLimitText = NSLocalizedString("IP 归属地服务已限流，请稍后重试", comment: "")

    public init(client: any GeoHTTPClient = URLSessionGeoHTTPClient(), defaults: UserDefaults? = .standard, now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client; self.defaults = defaults; self.now = now
        if let data = defaults?.data(forKey: "NetWhisker.IPLocationCache.v1"), let entries = try? JSONDecoder().decode([String: Entry].self, from: data) {
            cache = entries.filter { now().timeIntervalSince($0.value.date) >= 0 && now().timeIntervalSince($0.value.date) < 86_400 }
        } else { cache = [:] }
        if let data = defaults?.data(forKey: "NetWhisker.IPLocationRateLimit.v1"),
           let saved = try? JSONDecoder().decode(RateLimitEntry.self, from: data),
           now().timeIntervalSince(saved.created) >= 0 {
            // Never extend a stored restriction on restart or accept more than 24 hours.
            let until = min(saved.until, saved.created.addingTimeInterval(86_400))
            if until > now() {
                rateLimitedUntil = until
                rateLimitText = saved.text
            }
        }
    }

    public func locate(ip: String) async throws -> IPLocationResult {
        try Task.checkCancellation()
        guard let address = IPAddress(ip) else { return IPLocationResult(text: NSLocalizedString("无效 IP 地址", comment: ""), status: .notPublic) }
        guard address.isPublic else { return IPLocationResult(text: address.nonPublicReason ?? NSLocalizedString("非公网地址", comment: ""), status: .notPublic) }
        let key = address.value
        if let entry = cache[key], now().timeIntervalSince(entry.date) >= 0, now().timeIntervalSince(entry.date) < 86_400 { return entry.result }
        if let rateLimitedUntil, now() < rateLimitedUntil { return IPLocationResult(text: rateLimitText, status: .rateLimited) }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                if var flight = flights[key] {
                    flight.waiters[waiterID] = continuation
                    flights[key] = flight
                    return
                }
                let flightID = UUID()
                let task = Task {
                    let result: Result<IPLocationResult, Error>
                    do { result = .success(try await self.request(key)) }
                    catch { result = .failure(error) }
                    self.complete(key: key, id: flightID, result: result)
                }
                flights[key] = Flight(id: flightID, task: task, waiters: [waiterID: continuation])
            }
        } onCancel: {
            Task { await self.cancel(key: key, waiterID: waiterID) }
        }
    }

    private func request(_ ip: String) async throws -> IPLocationResult {
        if let rateLimitedUntil, now() < rateLimitedUntil { return IPLocationResult(text: rateLimitText, status: .rateLimited) }
        guard let url = URL(string: "https://api.db-ip.com/v2/free/\(ip)") else { return IPLocationResult(text: NSLocalizedString("无效 IP 地址", comment: ""), status: .failed) }
        do {
            let response = try await client.fetch(url)
            try Task.checkCancellation()
            let payload = try? JSONDecoder().decode(Payload.self, from: response.data)
            let providerError = [payload?.errorCode, payload?.error].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "：")
            let normalizedError = providerError.lowercased()
            let isBlocked = normalizedError.contains("blocked")
            let isLimited = response.status == 429 || normalizedError.contains("limit") || isBlocked
            if isLimited {
                let timestamp = now()
                let delay = max(60, min(response.retryAfter ?? (isBlocked ? 3_600 : 300), 86_400))
                let until = timestamp.addingTimeInterval(delay)
                rateLimitedUntil = until
                rateLimitText = providerError.isEmpty ? String(format: NSLocalizedString("DB-IP 已限流（HTTP %1$@），请稍后重试", comment: ""), "\(response.status)") : "DB-IP：\(providerError)"
                let entry = RateLimitEntry(created: timestamp, until: until, text: rateLimitText)
                if let data = try? JSONEncoder().encode(entry) { defaults?.set(data, forKey: rateLimitKey) }
                return IPLocationResult(text: rateLimitText, status: .rateLimited)
            }
            guard (200..<300).contains(response.status) else {
                return IPLocationResult(text: providerError.isEmpty ? String(format: NSLocalizedString("DB-IP 请求失败（HTTP %1$@）", comment: ""), "\(response.status)") : "DB-IP：\(providerError)", status: .failed)
            }
            guard providerError.isEmpty else { return IPLocationResult(text: "DB-IP：\(providerError)", status: .failed) }
            guard let payload, let returnedIP = payload.ipAddress, IPAddress(returnedIP)?.value == IPAddress(ip)?.value else {
                return IPLocationResult(text: NSLocalizedString("DB-IP 返回的 IP 不匹配或响应无效", comment: ""), status: .failed)
            }
            var parts: [String] = []
            for value in [payload.countryName, payload.stateProv, payload.city].compactMap({ $0 }) {
                let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && !parts.contains(value) { parts.append(value) }
            }
            return IPLocationResult(text: parts.isEmpty ? NSLocalizedString("DB-IP 未提供归属地", comment: "") : parts.joined(separator: " · "), status: parts.isEmpty ? .failed : .available)
        } catch {
            try Task.checkCancellation()
            return IPLocationResult(text: String(format: NSLocalizedString("IP 归属地查询失败：%1$@", comment: ""), "\(error.localizedDescription)"), status: .failed)
        }
    }
    private func complete(key: String, id: UUID, result: Result<IPLocationResult, Error>) {
        guard let flight = flights[key], flight.id == id else { return }
        flights[key] = nil
        if case .success(let location) = result, location.status == .available {
            let timestamp = now()
            cache = cache.filter { timestamp.timeIntervalSince($0.value.date) >= 0 && timestamp.timeIntervalSince($0.value.date) < 86_400 }
            cache[key] = Entry(date: timestamp, result: location)
            if let data = try? JSONEncoder().encode(cache) { defaults?.set(data, forKey: cacheKey) }
        }
        for continuation in flight.waiters.values { continuation.resume(with: result) }
    }
    private func cancel(key: String, waiterID: UUID) {
        guard var flight = flights[key], let waiter = flight.waiters.removeValue(forKey: waiterID) else { return }
        waiter.resume(throwing: CancellationError())
        if flight.waiters.isEmpty {
            flights[key] = nil
            flight.task.cancel()
        } else { flights[key] = flight }
    }
}
