import Darwin
import Foundation

public enum LocationAccountProvider: String, Sendable, CaseIterable {
    case proxycheck, ipinfo
    public var displayName: String { self == .proxycheck ? "proxycheck.io" : "IPinfo Lite" }
}

public protocol LocationCredentialProviding: Sendable {
    func credential(for provider: LocationAccountProvider) throws -> String?
}

public protocol LocationCredentialManaging: LocationCredentialProviding {
    func setCredential(_ value: String?, for provider: LocationAccountProvider) throws
}

public struct LocationCredentialStore: LocationCredentialManaging {
    private let directory: URL
    private static let filename = "locations.json"
    private static let readFailure = QueryFailure(NSLocalizedString("无法读取本机 IP 归属地凭据文件，请检查文件格式与访问权限。", comment: ""))
    private static let writeFailure = QueryFailure(NSLocalizedString("无法保存本机 IP 归属地凭据，请检查文件访问权限。", comment: ""))

    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "com.speshun.netwhisker/credentials", directoryHint: .isDirectory)) {
        self.directory = directory
    }

    public func credential(for provider: LocationAccountProvider) throws -> String? {
        guard let fd = try openDirectory(create: false) else { return nil }
        defer { close(fd) }
        let accounts = try readAccounts(in: fd)
        return try Self.validated(accounts[provider.rawValue], for: provider)
    }

    public func setCredential(_ value: String?, for provider: LocationAccountProvider) throws {
        let credential = try Self.validated(value, for: provider)
        guard let fd = try openDirectory(create: credential != nil) else { return }
        defer { close(fd) }

        // Lock the stable directory inode. The JSON inode changes with each atomic replacement.
        guard flock(fd, LOCK_EX) == 0 else { throw Self.writeFailure }
        var accounts = try readAccounts(in: fd)
        guard accounts[provider.rawValue] != credential else { return }
        accounts[provider.rawValue] = credential
        if accounts.isEmpty {
            guard unlinkat(fd, Self.filename, 0) == 0 || errno == ENOENT else { throw Self.writeFailure }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(accounts)
        try write(data, in: fd)
    }

    private func openDirectory(create: Bool) throws -> Int32? {
        if create {
            try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw Self.writeFailure }
        }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT && !create { return nil }
        guard fd >= 0 else { throw create ? Self.writeFailure : Self.readFailure }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_uid == geteuid(),
              attributes.st_mode & 0o777 == 0o700 || (create && fchmod(fd, 0o700) == 0) else {
            close(fd)
            throw create ? Self.writeFailure : Self.readFailure
        }
        return fd
    }

    private func readAccounts(in directoryFD: Int32) throws -> [String: String] {
        let fd = openat(directoryFD, Self.filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return [:] }
        guard fd >= 0 else { throw Self.readFailure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_uid == geteuid(),
              attributes.st_mode & S_IFMT == S_IFREG, attributes.st_mode & 0o077 == 0 else { throw Self.readFailure }
        // Even maximally escaped keys for both providers fit within this bound.
        let limit = 32 * 1024
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
              let accounts = try? JSONDecoder().decode([String: String].self, from: data) else { throw Self.readFailure }
        return accounts
    }

    private func write(_ data: Data, in directoryFD: Int32) throws {
        let staging = ".locations-" + UUID().uuidString
        let fd = openat(directoryFD, staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.writeFailure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { unlinkat(directoryFD, staging, 0) }
        guard fchmod(fd, 0o600) == 0 else { throw Self.writeFailure }
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch { throw Self.writeFailure }
        guard renameat(directoryFD, staging, directoryFD, Self.filename) == 0 else { throw Self.writeFailure }
    }

    private static func validated(_ value: String?, for provider: LocationAccountProvider) throws -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        guard trimmed.utf8.count <= 2_000, trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw QueryFailure(String(format: NSLocalizedString("%1$@ 凭据格式无效。", comment: ""), "\(provider.displayName)"))
        }
        return trimmed
    }
}
