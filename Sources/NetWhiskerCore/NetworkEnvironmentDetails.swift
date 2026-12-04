import Foundation
import Network
import Observation

public struct EnvironmentField: Hashable, Sendable {
    public let label: String
    public let value: String

    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

public struct EnvironmentGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let summary: String?
    public let fields: [EnvironmentField]

    public init(id: String, title: String, symbol: String, summary: String? = nil, fields: [EnvironmentField]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.fields = fields
    }
}

public struct NetworkEnvironmentDetails: Equatable, Sendable {
    public let configuration: [EnvironmentGroup]
    public let interfaces: [EnvironmentGroup]
    public let updatedAt: Date
    public let configurationError: String?
    public let interfacesError: String?

    public init(configuration: [EnvironmentGroup], interfaces: [EnvironmentGroup],
                updatedAt: Date = Date(), configurationError: String? = nil, interfacesError: String? = nil) {
        self.configuration = configuration
        self.interfaces = interfaces
        self.updatedAt = updatedAt
        self.configurationError = configurationError
        self.interfacesError = interfacesError
    }

    @concurrent static func read(path: EnvironmentGroup?) async -> Self {
        var groups = [path].compactMap { $0 }
        var errorMessage: String?
        if !Task.isCancelled {
            do { groups += try EnvironmentConfiguration.read() }
            catch { errorMessage = error.localizedDescription }
        }
        var interfaces: [EnvironmentGroup] = []
        var interfacesError: String?
        if !Task.isCancelled {
            do { interfaces = try EnvironmentInterfaces.read() }
            catch { interfacesError = error.localizedDescription }
        }
        return Self(configuration: groups, interfaces: interfaces, configurationError: errorMessage,
                    interfacesError: interfacesError)
    }
}

extension NWPath {
    var environmentGroup: EnvironmentGroup {
        let connection: String
        switch status {
        case .satisfied: connection = NSLocalizedString("路径可用", comment: "")
        case .requiresConnection: connection = NSLocalizedString("等待连接", comment: "")
        case .unsatisfied: connection = NSLocalizedString("路径不可用", comment: "")
        @unknown default: connection = NSLocalizedString("状态未知", comment: "")
        }
        var fields = [EnvironmentField(NSLocalizedString("连接状态", comment: ""), connection)]
        let types: [(NWInterface.InterfaceType, String)] = [
            (.wifi, "Wi-Fi"), (.wiredEthernet, NSLocalizedString("以太网", comment: "")), (.cellular, NSLocalizedString("蜂窝网络", comment: "")),
            (.loopback, NSLocalizedString("回环", comment: "")), (.other, NSLocalizedString("其他", comment: ""))
        ]
        let inUse = types.compactMap { usesInterfaceType($0.0) ? $0.1 : nil }
        if !inUse.isEmpty { fields.append(.init(NSLocalizedString("路径使用的接口类型", comment: ""), inUse.joined(separator: "、"))) }
        let protocols = [(supportsIPv4, "IPv4"), (supportsIPv6, "IPv6"), (supportsDNS, "DNS")]
            .compactMap { $0.0 ? $0.1 : nil }
        if !protocols.isEmpty { fields.append(.init(NSLocalizedString("路径支持", comment: ""), protocols.joined(separator: "、"))) }
        fields.append(.init(NSLocalizedString("高成本网络", comment: ""), isExpensive ? NSLocalizedString("是", comment: "") : NSLocalizedString("否", comment: "")))
        fields.append(.init(NSLocalizedString("低数据模式", comment: ""), isConstrained ? NSLocalizedString("开启", comment: "") : NSLocalizedString("关闭", comment: "")))
        return EnvironmentGroup(id: "system.path", title: NSLocalizedString("系统网络路径", comment: ""), symbol: "point.3.connected.trianglepath.dotted",
                                summary: connection, fields: fields)
    }
}

/// Only the visible environment page requests detailed local snapshots. At most one
/// read runs at a time, and changes arriving during a read share one follow-up.
@MainActor @Observable
public final class NetworkEnvironmentInspector {
    public private(set) var details: NetworkEnvironmentDetails?
    public private(set) var isLoading = false
    @ObservationIgnored private let read: @Sendable (EnvironmentGroup?) async -> NetworkEnvironmentDetails
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var path: EnvironmentGroup?

    init(read: @escaping @Sendable (EnvironmentGroup?) async -> NetworkEnvironmentDetails = NetworkEnvironmentDetails.read) {
        self.read = read
    }

    func update(visible: Bool, changed: Bool, path: EnvironmentGroup?) {
        let wasVisible = isVisible
        isVisible = visible
        guard visible else {
            if wasVisible {
                task?.cancel()
                pending = false
                isLoading = false
                details = nil
                self.path = nil
            }
            return
        }
        guard !wasVisible || changed else { return }
        self.path = path
        pending = true
        isLoading = true
        startRead()
    }

    private func startRead() {
        guard pending, task == nil else { return }
        pending = false
        task = Task { [weak self, read, path] in
            let snapshot = await read(path)
            guard let self else { return }
            task = nil
            if isVisible && !Task.isCancelled { details = snapshot }
            if pending { startRead() } else { isLoading = false }
        }
    }
}
