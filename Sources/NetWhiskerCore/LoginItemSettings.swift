import Foundation
import Observation
import ServiceManagement

public enum LoginItemStatus: Sendable, Equatable {
    case enabled, notRegistered, requiresApproval, notFound, unknown
}

public protocol LoginItemServicing: Sendable {
    func status() async throws -> LoginItemStatus
    func register() async throws
    func unregister() async throws
    func openSystemSettings() async
}

/// Synchronous ServiceManagement IPC runs on this actor, never on the UI actor.
public actor SystemLoginItemService: LoginItemServicing {
    public init() {}

    public func status() -> LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .notRegistered
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .unknown
        }
    }

    public func register() throws {
        try Task.checkCancellation()
        try SMAppService.mainApp.register()
    }

    public func unregister() async throws {
        try Task.checkCancellation()
        // Apple's completion fires after unregistration finishes; wait for it before readback.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            SMAppService.mainApp.unregister { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    public func openSystemSettings() async {
        await MainActor.run { SMAppService.openSystemSettingsLoginItems() }
    }
}

@MainActor @Observable
public final class LoginItemSettings {
    public private(set) var status: LoginItemStatus = .unknown
    public private(set) var isBusy = true
    public private(set) var errorMessage: String?
    @ObservationIgnored private let service: any LoginItemServicing

    /// Initialization only reads status. It never changes registration or opens another app.
    public init(service: any LoginItemServicing = SystemLoginItemService()) {
        self.service = service
        Task { [weak self] in await self?.readInitialStatus() }
    }

    public var isEnabled: Bool { status == .enabled }

    public var statusMessage: String {
        switch status {
        case .enabled: NSLocalizedString("已开启登录启动。", comment: "")
        case .notRegistered: NSLocalizedString("未开启登录启动。", comment: "")
        case .requiresApproval: NSLocalizedString("需在系统设置中允许登录启动。", comment: "")
        case .notFound: NSLocalizedString("系统未找到此应用的登录项。", comment: "")
        case .unknown: NSLocalizedString("暂时无法确定登录启动状态。", comment: "")
        }
    }

    public func refresh() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        await readStatus()
        isBusy = false
    }

    /// Call only from an explicit user action. The switch always reflects read-back status.
    public func setEnabled(_ enabled: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try Task.checkCancellation()
            let current = try await service.status()
            status = current
            try Task.checkCancellation()
            if enabled {
                // A pending/denied registration needs System Settings, not another register call.
                if current != .enabled && current != .requiresApproval { try await service.register() }
            } else if current != .notRegistered {
                try await service.unregister()
            }
        } catch {
            if Self.isCancellation(error) { errorMessage = NSLocalizedString("已取消更改登录启动设置。", comment: "") }
            else { errorMessage = String(format: NSLocalizedString("更改登录启动设置失败：%1$@", comment: ""), "\(error.localizedDescription)") }
        }
        // Even an error or cancelled task may follow a system-side change. Never guess its result.
        await readStatus(preserveExistingError: true)
    }

    /// Navigation is also explicit: registration and refresh never open System Settings.
    public func openSystemSettings() async { await service.openSystemSettings() }

    private func readInitialStatus() async {
        await readStatus()
        isBusy = false
    }

    private func readStatus(preserveExistingError: Bool = false) async {
        do { status = try await service.status() }
        catch {
            status = .unknown
            let message = String(format: NSLocalizedString("读取登录启动状态失败：%1$@", comment: ""), "\(error.localizedDescription)")
            if preserveExistingError, let previous = errorMessage { errorMessage = previous + " " + message }
            else { errorMessage = message }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let error = error as NSError
        return (error.domain == NSCocoaErrorDomain && error.code == CocoaError.Code.userCancelled.rawValue) ||
            (error.domain == NSOSStatusErrorDomain && error.code == -60006)
    }
}
