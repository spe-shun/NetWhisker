import Foundation
import Testing
@testable import NetWhiskerCore

@MainActor
struct LoginItemSettingsTests {
    private func settled(_ settings: LoginItemSettings) async throws {
        for _ in 0..<200 {
            if !settings.isBusy { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("登录启动设置未结束读取")
        throw LoginItemMockError.failed
    }

    @Test(arguments: [LoginItemStatus.enabled, .notRegistered, .requiresApproval, .notFound, .unknown])
    func initializationAndRefreshOnlyReadActualStatus(_ status: LoginItemStatus) async throws {
        let service = LoginItemMockService(status: status)
        let settings = LoginItemSettings(service: service)
        #expect(settings.isBusy)
        try await settled(settings)
        #expect(settings.status == status)
        #expect(settings.isEnabled == (status == .enabled))
        #expect(await service.registerCalls == 0)
        #expect(await service.unregisterCalls == 0)
        #expect(await service.settingsCalls == 0)
        await service.changeStatus(.notRegistered)
        await settings.refresh()
        #expect(settings.status == .notRegistered)
        await service.changeStatus(.enabled)
        await settings.refresh()
        #expect(settings.isEnabled)
        #expect(await service.registerCalls == 0)
        #expect(await service.unregisterCalls == 0)
    }

    @Test func explicitEnableAndDisableWaitForReadback() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.setEnabled(true)
        #expect(settings.status == .enabled)
        #expect(await service.registerCalls == 1)
        #expect(await service.reads == 3)
        #expect(settings.errorMessage == nil)
        await settings.setEnabled(false)
        #expect(settings.status == .notRegistered)
        #expect(await service.unregisterCalls == 1)
        #expect(await service.reads == 5)
        #expect(await service.settingsCalls == 0)
    }

    @Test func approvalIsNotReportedAsEnabledAndCanBeCancelled() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        await service.configureRegistration(status: .requiresApproval)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.setEnabled(true)
        #expect(settings.status == .requiresApproval)
        #expect(!settings.isEnabled)
        #expect(settings.statusMessage.contains("系统设置"))
        #expect(await service.settingsCalls == 0)
        await settings.setEnabled(true)
        #expect(await service.registerCalls == 1)
        await settings.setEnabled(false)
        #expect(await service.unregisterCalls == 1)
        #expect(settings.status == .notRegistered)
    }

    @Test func registrationReturningWithoutEnablementDoesNotFakeSuccess() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        await service.configureRegistration(status: .notRegistered)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.setEnabled(true)
        #expect(settings.status == .notRegistered)
        #expect(!settings.isEnabled)
        #expect(await service.reads == 3)
    }

    @Test func failedRegistrationAndFailedRemovalPreserveActualState() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        await service.configureRegistration(status: nil, fails: true)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.setEnabled(true)
        #expect(!settings.isEnabled)
        #expect(settings.errorMessage?.contains("失败") == true)
        #expect(await service.reads == 3)
        await service.changeStatus(.enabled)
        await service.configureUnregistration(fails: true)
        await settings.setEnabled(false)
        #expect(settings.isEnabled)
        #expect(settings.errorMessage?.contains("失败") == true)
        #expect(await service.reads == 5)
    }

    @Test func partialSystemChangeIsReadBackEvenWhenRegistrationThrows() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        await service.configureRegistration(status: .requiresApproval, fails: true)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.setEnabled(true)
        #expect(settings.status == .requiresApproval)
        #expect(!settings.isEnabled)
        #expect(settings.errorMessage != nil)
    }

    @Test func cancellationStillReadsBackAndDoesNotEnable() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        await service.configureRegistration(status: nil, cancelled: true)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.setEnabled(true)
        #expect(settings.status == .notRegistered)
        #expect(settings.errorMessage?.contains("取消") == true)
        #expect(await service.reads == 3)
        #expect(!settings.isBusy)
    }

    @Test func duplicateActionsAndRefreshCannotOverlapAnOperation() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        await service.configureRegistration(status: .enabled, hold: true)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        let first = Task { await settings.setEnabled(true) }
        for _ in 0..<200 {
            if await service.registerCalls == 1 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(settings.isBusy)
        #expect(!settings.isEnabled)
        await settings.setEnabled(true)
        await settings.setEnabled(false)
        await settings.refresh()
        #expect(await service.registerCalls == 1)
        #expect(await service.unregisterCalls == 0)
        #expect(await service.reads == 2)
        await service.releaseRegistration()
        await first.value
        #expect(settings.isEnabled)
        #expect(!settings.isBusy)
        #expect(await service.maximumConcurrentMutations == 1)
    }

    @Test func anAlreadyCancelledActionCannotRegister() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        let action = Task {
            try? await Task.sleep(for: .milliseconds(50))
            await settings.setEnabled(true)
        }
        action.cancel()
        await action.value
        #expect(await service.registerCalls == 0)
        #expect(await service.unregisterCalls == 0)
        #expect(settings.status == .notRegistered)
        #expect(settings.errorMessage?.contains("取消") == true)
        #expect(!settings.isBusy)
    }

    @Test func externalChangeIsRecheckedBeforeAttemptingMutation() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        // The user enabled login startup in System Settings after the model last refreshed.
        await service.changeStatus(.enabled)
        await settings.setEnabled(true)
        #expect(settings.isEnabled)
        #expect(await service.registerCalls == 0)
        await service.changeStatus(.notRegistered)
        await settings.setEnabled(false)
        #expect(!settings.isEnabled)
        #expect(await service.unregisterCalls == 0)
    }

    @Test func failedReadbackMakesStatusUnknown() async throws {
        let service = LoginItemMockService(status: .notRegistered)
        await service.configureRegistration(status: .enabled, failReadback: true)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.setEnabled(true)
        #expect(settings.status == .unknown)
        #expect(!settings.isEnabled)
        #expect(settings.errorMessage?.contains("读取") == true)
        await service.setReadFailure(false)
        await settings.refresh()
        #expect(settings.isEnabled)
        #expect(settings.errorMessage == nil)
    }

    @Test func initialReadFailureDoesNotWriteAndCanRecover() async throws {
        let service = LoginItemMockService(status: .enabled)
        await service.setReadFailure(true)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        #expect(settings.status == .unknown)
        #expect(settings.errorMessage != nil)
        #expect(await service.registerCalls == 0)
        #expect(await service.unregisterCalls == 0)
        await service.setReadFailure(false)
        await settings.refresh()
        #expect(settings.status == .enabled)
        #expect(settings.errorMessage == nil)
    }

    @Test func opensSystemSettingsOnlyOnExplicitNavigation() async throws {
        let service = LoginItemMockService(status: .requiresApproval)
        let settings = LoginItemSettings(service: service)
        try await settled(settings)
        await settings.refresh()
        await settings.setEnabled(true)
        #expect(await service.settingsCalls == 0)
        await settings.openSystemSettings()
        #expect(await service.settingsCalls == 1)
        #expect(await service.registerCalls == 0)
        #expect(await service.unregisterCalls == 0)
    }
}

private enum LoginItemMockError: LocalizedError {
    case failed
    var errorDescription: String? { "模拟系统服务失败" }
}

private actor LoginItemMockService: LoginItemServicing {
    private var current: LoginItemStatus
    private var readFails = false
    private var registrationStatus: LoginItemStatus? = .enabled
    private var registrationFails = false
    private var registrationCancelled = false
    private var registrationHeld = false
    private var readbackFails = false
    private var unregistrationFails = false
    private var registrationContinuation: CheckedContinuation<Void, Never>?
    private var activeMutations = 0
    private(set) var maximumConcurrentMutations = 0
    private(set) var reads = 0
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    private(set) var settingsCalls = 0

    init(status: LoginItemStatus) { current = status }
    func changeStatus(_ status: LoginItemStatus) { current = status }
    func setReadFailure(_ fails: Bool) { readFails = fails }
    func configureRegistration(status: LoginItemStatus?, fails: Bool = false, cancelled: Bool = false, hold: Bool = false, failReadback: Bool = false) {
        registrationStatus = status; registrationFails = fails; registrationCancelled = cancelled
        registrationHeld = hold; readbackFails = failReadback
    }
    func configureUnregistration(fails: Bool) { unregistrationFails = fails }
    func releaseRegistration() { registrationContinuation?.resume(); registrationContinuation = nil }
    func status() throws -> LoginItemStatus {
        reads += 1
        if readFails { throw LoginItemMockError.failed }
        return current
    }
    func register() async throws {
        registerCalls += 1; activeMutations += 1
        maximumConcurrentMutations = max(maximumConcurrentMutations, activeMutations)
        defer { activeMutations -= 1 }
        if registrationHeld { await withCheckedContinuation { registrationContinuation = $0 } }
        if let registrationStatus { current = registrationStatus }
        if readbackFails { readFails = true }
        if registrationCancelled { throw CancellationError() }
        if registrationFails { throw LoginItemMockError.failed }
    }
    func unregister() throws {
        unregisterCalls += 1
        if unregistrationFails { throw LoginItemMockError.failed }
        current = .notRegistered
    }
    func openSystemSettings() { settingsCalls += 1 }
}
