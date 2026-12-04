import Darwin
import dnssd
import Foundation

public struct IPLocationResult: Sendable, Codable, Equatable {
    public enum Status: String, Sendable, Codable { case available, notPublic, failed, rateLimited }
    public let text: String
    public let status: Status
    public init(text: String, status: Status) { self.text = text; self.status = status }
}

public struct AddressResult: Identifiable, Sendable, Codable, Equatable {
    public var id: String { ip }
    public let ip: String
    public let family: String
    public let interface: String?
    public let routeError: String?
    public let location: IPLocationResult
    public var browserLeaksURL: URL? { IPAddress(ip)?.browserLeaksURL }
    public init(ip: String, family: String, interface: String?, routeError: String? = nil, location: IPLocationResult) {
        self.ip = ip; self.family = family; self.interface = interface; self.routeError = routeError; self.location = location
    }
}

public struct DomainQueryResult: Sendable, Codable, Equatable {
    public let domain: String
    public let addresses: [AddressResult]
    /// Wall time for the complete local operation; never an upstream DNS latency measurement.
    public let elapsed: TimeInterval
    public let warnings: [String]
    public init(domain: String, addresses: [AddressResult], elapsed: TimeInterval, warnings: [String] = []) {
        self.domain = domain; self.addresses = addresses; self.elapsed = elapsed; self.warnings = warnings
    }
}

public protocol DomainQuerying: Sendable {
    func query(domain: String) async throws -> DomainQueryResult
    func query(domain: String, dnsTimeout: TimeInterval) async throws -> DomainQueryResult
}

public extension DomainQuerying {
    func query(domain: String, dnsTimeout: TimeInterval) async throws -> DomainQueryResult {
        try await query(domain: domain)
    }
}

public struct DNSAddressSnapshot: Sendable {
    public let addresses: [String]
    public let warnings: [String]
    public init(addresses: [String], warnings: [String] = []) { self.addresses = addresses; self.warnings = warnings }
}
public protocol DNSAddressResolving: Sendable { func resolve(domain: String) async throws -> DNSAddressSnapshot }
public protocol IPRouteLookingUp: Sendable { func interface(for ip: String) async throws -> String }
public protocol IPLocating: Sendable { func locate(ip: String) async throws -> IPLocationResult }

public struct QueryFailure: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public final class SystemDomainQueryEngine: DomainQuerying, Sendable {
    private let resolver: (any DNSAddressResolving)?
    private let router: any IPRouteLookingUp
    private let locator: any IPLocating
    public init(resolver: (any DNSAddressResolving)? = nil, router: any IPRouteLookingUp = SystemRouteLookup(), locator: any IPLocating = SystemIPLocationService()) {
        self.resolver = resolver; self.router = router; self.locator = locator
    }
    public func query(domain: String) async throws -> DomainQueryResult {
        try await query(domain: domain, dnsTimeout: 7)
    }

    public func query(domain: String, dnsTimeout: TimeInterval) async throws -> DomainQueryResult {
        try Task.checkCancellation()
        let start = ContinuousClock.now
        let activeResolver = resolver ?? SystemDNSResolver(timeout: dnsTimeout)
        let snapshot = try await activeResolver.resolve(domain: domain)
        try Task.checkCancellation()
        let addresses = Array(Set(snapshot.addresses)).sorted()
        guard !addresses.isEmpty else { throw QueryFailure(NSLocalizedString("没有 IPv4 或 IPv6 记录", comment: "")) }
        let results = try await withThrowingTaskGroup(of: AddressResult.self) { group in
            var next = addresses.makeIterator()
            for _ in 0..<min(3, addresses.count) {
                if let ip = next.next() { group.addTask { try await self.enrich(ip) } }
            }
            var results: [AddressResult] = []
            while let result = try await group.next() {
                results.append(result)
                if let ip = next.next() { group.addTask { try await self.enrich(ip) } }
            }
            return results.sorted { ($0.family, $0.ip) < ($1.family, $1.ip) }
        }
        try Task.checkCancellation()
        let duration = start.duration(to: .now)
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return DomainQueryResult(domain: domain, addresses: results, elapsed: seconds, warnings: snapshot.warnings)
    }
    private func enrich(_ ip: String) async throws -> AddressResult {
        try Task.checkCancellation()
        async let route = routeResult(ip)
        async let location = locator.locate(ip: ip)
        let (routing, geolocation) = try await (route, location)
        try Task.checkCancellation()
        return AddressResult(ip: ip, family: IPAddress(ip)?.family ?? "IP", interface: routing.0, routeError: routing.1, location: geolocation)
    }
    private func routeResult(_ ip: String) async throws -> (String?, String?) {
        do { return (try await router.interface(for: ip), nil) }
        catch is CancellationError { throw CancellationError() }
        catch { return (nil, error.localizedDescription) }
    }
}

public struct SystemDNSResolver: DNSAddressResolving {
    public let timeout: TimeInterval
    public init(timeout: TimeInterval = 7) { self.timeout = timeout }
    public func resolve(domain: String) async throws -> DNSAddressSnapshot {
        try Task.checkCancellation()
        // Independent subscriptions guarantee an IPv4 completion cannot prematurely cancel IPv6.
        async let ipv4 = DNSFamilyOperation(domain: domain, family: DNSServiceProtocol(kDNSServiceProtocol_IPv4), timeout: timeout).run()
        async let ipv6 = DNSFamilyOperation(domain: domain, family: DNSServiceProtocol(kDNSServiceProtocol_IPv6), timeout: timeout).run()
        let (v4, v6) = try await (ipv4, ipv6)
        let addresses = Array(Set(v4.addresses + v6.addresses)).sorted()
        let warnings = v4.warnings + v6.warnings
        guard !addresses.isEmpty else { throw QueryFailure(warnings.isEmpty ? NSLocalizedString("没有 IPv4 或 IPv6 记录", comment: "") : warnings.joined(separator: "；")) }
        return DNSAddressSnapshot(addresses: addresses, warnings: warnings)
    }
}

/// All mutable state and DNSServiceRef lifetime are confined to queue, including deallocation.
private final class DNSFamilyOperation: @unchecked Sendable {
    private let queue = DispatchQueue(label: "NetWhisker.address-lookup")
    private let domain: String
    private let family: DNSServiceProtocol
    private let timeout: TimeInterval
    private var reference: DNSServiceRef?
    private var continuation: CheckedContinuation<DNSAddressSnapshot, Error>?
    private var timer: DispatchWorkItem?
    private var addresses = Set<String>()
    private var finished = false
    private var cancelled = false
    private var familyName: String { family == kDNSServiceProtocol_IPv4 ? "IPv4" : "IPv6" }
    init(domain: String, family: DNSServiceProtocol, timeout: TimeInterval) {
        self.domain = domain; self.family = family; self.timeout = timeout
    }
    func run() async throws -> DNSAddressSnapshot {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.complete(.failure(CancellationError()))
            }
        }
    }
    private func start(_ continuation: CheckedContinuation<DNSAddressSnapshot, Error>) {
        self.continuation = continuation
        if cancelled { complete(.failure(CancellationError())); return }
        let error = DNSServiceGetAddrInfo(&reference, DNSServiceFlags(kDNSServiceFlagsReturnIntermediates | kDNSServiceFlagsTimeout), 0, family, domain, { _, flags, _, error, _, address, _, context in
            guard let context else { return }
            let operation = Unmanaged<DNSFamilyOperation>.fromOpaque(context).takeUnretainedValue()
            operation.receive(flags: flags, error: error, address: address)
        }, Unmanaged.passUnretained(self).toOpaque())
        guard error == kDNSServiceErr_NoError, let reference else {
            complete(.success(DNSAddressSnapshot(addresses: [], warnings: [String(format: NSLocalizedString("%1$@ 查询失败（%2$@）", comment: ""), "\(familyName)", "\(error)")]))); return
        }
        let dispatchError = DNSServiceSetDispatchQueue(reference, queue)
        guard dispatchError == kDNSServiceErr_NoError else {
            complete(.success(DNSAddressSnapshot(addresses: [], warnings: [String(format: NSLocalizedString("%1$@ 查询启动失败（%2$@）", comment: ""), "\(familyName)", "\(dispatchError)")]))); return
        }
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.complete(.success(DNSAddressSnapshot(addresses: self.addresses.sorted(), warnings: [String(format: NSLocalizedString("%1$@ 查询超时，结果可能不完整", comment: ""), "\(self.familyName)")])))
        }
        timer = deadline
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
    }
    private func receive(flags: DNSServiceFlags, error: DNSServiceErrorType, address: UnsafePointer<sockaddr>?) {
        guard !finished else { return }
        if error == kDNSServiceErr_NoSuchRecord {
            complete(.success(DNSAddressSnapshot(addresses: addresses.sorted()))); return
        }
        guard error == kDNSServiceErr_NoError else {
            let detail = error == kDNSServiceErr_Timeout ? NSLocalizedString("查询超时，结果可能不完整", comment: "") : String(format: NSLocalizedString("查询失败（%1$@）", comment: ""), "\(error)")
            complete(.success(DNSAddressSnapshot(addresses: addresses.sorted(), warnings: ["\(familyName) \(detail)"]))); return
        }
        if let address {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = address.pointee.sa_family == sa_family_t(AF_INET) ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
            if getnameinfo(address, socklen_t(length), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(decoding: host.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0 { addresses.insert(ip) }
                else { addresses.remove(ip) }
            }
        }
        if !addresses.isEmpty, flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 {
            complete(.success(DNSAddressSnapshot(addresses: addresses.sorted())))
        }
    }
    private func complete(_ result: Result<DNSAddressSnapshot, Error>) {
        // Cancellation may arrive before start installs its continuation.
        guard let continuation, !finished else { return }
        finished = true
        timer?.cancel(); timer = nil
        if let reference { DNSServiceRefDeallocate(reference); self.reference = nil }
        self.continuation = nil
        continuation.resume(with: result)
    }
}

public struct SystemRouteLookup: IPRouteLookingUp {
    public init() {}
    public func interface(for ip: String) async throws -> String {
        guard let address = IPAddress(ip) else { throw QueryFailure(NSLocalizedString("无效 IP 地址", comment: "")) }
        let arguments = ["-n", "get"] + (address.family == "IPv6" ? ["-inet6"] : []) + [address.value]
        let output = try await RouteProcessOperation(arguments: arguments).run()
        guard let value = Self.parseInterface(output) else { throw QueryFailure(NSLocalizedString("系统未返回路由接口", comment: "")) }
        return value
    }
    public static func parseInterface(_ output: String) -> String? {
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "interface", !parts[1].isEmpty { return parts[1] }
        }
        return nil
    }
}

/// route output is bounded to a few KB; stdout/stderr are drained once it exits.
private final class RouteProcessOperation: @unchecked Sendable {
    private let queue = DispatchQueue(label: "NetWhisker.route")
    private let process = Process()
    private let output = Pipe()
    private let errors = Pipe()
    private var continuation: CheckedContinuation<String, Error>?
    private var cancelled = false
    private var completionError: Error?
    private let arguments: [String]
    init(arguments: [String]) { self.arguments = arguments }
    func run() async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            self.queue.async { self.cancelled = true; self.stop(CancellationError()) }
        }
    }
    private func start(_ continuation: CheckedContinuation<String, Error>) {
        self.continuation = continuation
        if cancelled { finish(.failure(CancellationError())); return }
        process.executableURL = URL(fileURLWithPath: "/sbin/route")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = errors
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.didExit() }
        }
        do { try process.run() }
        catch { finish(.failure(error)); return }
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.stop(QueryFailure(NSLocalizedString("系统路由查询超时", comment: "")))
        }
    }
    private func stop(_ error: Error) {
        guard continuation != nil else { return }
        completionError = error
        if process.isRunning {
            process.terminate()
            queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self, self.process.isRunning else { return }
                kill(self.process.processIdentifier, SIGKILL)
            }
        } else { finish(.failure(error)) }
    }
    private func didExit() {
        guard continuation != nil else { return }
        if let completionError { finish(.failure(completionError)); return }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errorText = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus == 0 { finish(.success(text)) }
        else { finish(.failure(QueryFailure(errorText.isEmpty ? NSLocalizedString("系统路由查询失败", comment: "") : errorText))) }
    }
    private func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        process.terminationHandler = nil
        continuation.resume(with: result)
    }
}
