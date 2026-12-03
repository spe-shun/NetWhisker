import Darwin
import Foundation
import Testing
@testable import NetWhiskerCore

struct LocationCredentialStoreTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NetWhisker.credentials." + UUID().uuidString)
        var directory: URL { root.appendingPathComponent("credentials", isDirectory: true) }
        var store: LocationCredentialStore { LocationCredentialStore(directory: directory) }
        var file: URL { directory.appendingPathComponent("locations.json") }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func missingAccountsCreateNothingAndSavedAccountsArePrivate() throws {
        let f = Fixture()
        defer { f.clean() }
        #expect(try f.store.credential(for: .ipinfo) == nil)
        try f.store.setCredential(nil, for: .ipinfo)
        #expect(!FileManager.default.fileExists(atPath: f.root.path))
        try f.store.setCredential(" example-key\n", for: .proxycheck)
        try f.store.setCredential("example-token", for: .ipinfo)
        let attributes = try FileManager.default.attributesOfItem(atPath: f.directory.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: f.file.path)
        #expect(fileAttributes[.posixPermissions] as? Int == 0o600)
        #expect(try f.store.credential(for: .proxycheck) == "example-key")
        #expect(try f.store.credential(for: .ipinfo) == "example-token")
        try f.store.setCredential("  ", for: .ipinfo)
        #expect(try f.store.credential(for: .ipinfo) == nil)
        #expect(try f.store.credential(for: .proxycheck) == "example-key")
        try f.store.setCredential(nil, for: .proxycheck)
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
    }

    @Test func validatesBeforeReplacingAndPreservesDamagedConfig() throws {
        let f = Fixture()
        defer { f.clean() }
        try f.store.setCredential("synthetic-key", for: .proxycheck)
        #expect(throws: QueryFailure.self) { try f.store.setCredential("bad value", for: .proxycheck) }
        #expect(try f.store.credential(for: .proxycheck) == "synthetic-key")
        let bad = Data("damaged synthetic document".utf8)
        try bad.write(to: f.file)
        #expect(throws: QueryFailure.self) { _ = try f.store.credential(for: .proxycheck) }
        #expect(throws: QueryFailure.self) { try f.store.setCredential("synthetic-token", for: .ipinfo) }
        #expect(try Data(contentsOf: f.file) == bad)
    }

    @Test func concurrentStoreInstancesRetainBothEdits() async throws {
        let f = Fixture()
        defer { f.clean() }
        for iteration in 0..<8 {
            try f.store.setCredential(nil, for: .ipinfo)
            try f.store.setCredential(nil, for: .proxycheck)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for provider in LocationAccountProvider.allCases {
                    group.addTask { try f.store.setCredential(provider.rawValue + String(iteration), for: provider) }
                }
                try await group.waitForAll()
            }
            for provider in LocationAccountProvider.allCases {
                #expect(try f.store.credential(for: provider) == provider.rawValue + String(iteration))
            }
        }
    }

    @Test func refusesUnsafeFileOrDirectoryAndKeepsLinkedFileUntouched() throws {
        let f = Fixture()
        defer { f.clean() }
        try f.store.setCredential("synthetic-key", for: .proxycheck)
        let elsewhere = f.root.appendingPathComponent("outside.json")
        try FileManager.default.moveItem(at: f.file, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: f.file, withDestinationURL: elsewhere)
        let original = try Data(contentsOf: elsewhere)
        #expect(throws: QueryFailure.self) { _ = try f.store.credential(for: .proxycheck) }
        #expect(throws: QueryFailure.self) { try f.store.setCredential("replacement", for: .proxycheck) }
        #expect(try Data(contentsOf: elsewhere) == original)
        try FileManager.default.removeItem(at: f.file)
        try FileManager.default.moveItem(at: elsewhere, to: f.file)
        #expect(chmod(f.file.path, 0o644) == 0)
        #expect(throws: QueryFailure.self) { _ = try f.store.credential(for: .proxycheck) }
        let alias = f.root.appendingPathComponent("linked-dir")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.directory)
        let linkedStore = LocationCredentialStore(directory: alias)
        #expect(throws: QueryFailure.self) { try linkedStore.setCredential("replacement", for: .proxycheck) }
    }
}
