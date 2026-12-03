import Foundation

/// Fixed, read-only system reports. Both commands use numeric local state.
enum LocalNetworkReport {
    case resolvers, routes

    func read() throws -> String {
        let process = Process()
        let title: String
        switch self {
        case .resolvers:
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
            process.arguments = ["--dns"]
            title = "系统 DNS"
        case .routes:
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
            process.arguments = ["-rn", "-W"]
            title = "路由表"
        }
        process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = "读取\(title)失败或超时（\(process.terminationStatus)）。"
            if self == .resolvers { throw DNSConfigurationError.failure(message) }
            throw QueryFailure(message)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
