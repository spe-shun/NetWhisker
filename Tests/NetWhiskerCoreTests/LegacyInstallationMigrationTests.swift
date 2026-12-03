import Foundation
import Security
import Testing
@testable import NetWhiskerCore

struct LegacyInstallationMigrationTests {
    private struct Installation {
        let old = "NetWhiskerTest.old." + UUID().uuidString
        let new = "NetWhiskerTest.new." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var support: URL { root.appendingPathComponent("Support") }
        var caches: URL { root.appendingPathComponent("Caches") }
        var oldPrefs: UserDefaults { UserDefaults(suiteName: old)! }
        var newPrefs: UserDefaults { UserDefaults(suiteName: new)! }

        func icons(_ domain: String, _ base: URL) -> URL { base.appendingPathComponent(domain + "/site-icons") }
        func icon(_ nibble: Character) -> String { String(repeating: String(nibble), count: 64) + ".json" }
        func writeIcon(_ content: String, at folder: URL, named name: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(content.utf8).write(to: folder.appendingPathComponent(name))
        }
        func run() throws {
            try LegacyInstallationMigration.migrate(from: old, to: new, support: support, caches: caches)
        }
        func clean() {
            oldPrefs.removePersistentDomain(forName: old)
            newPrefs.removePersistentDomain(forName: new)
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent(new + ".migration.lock"))
        }
    }

    @Test func hostLaunchUsesStandardPreferencesForItsOwnBundleDomain() throws {
        let domain = LegacyInstallationMigration.newBundleID
        let preferences = try LegacyInstallationMigration.destinationDefaults(for: domain, applicationDomain: domain)
        #expect(preferences === UserDefaults.standard)
    }

    @Test func mergesKnownKeysAndIconGenerationsWithoutOverwritingOrResurrecting() throws {
        let f = Installation()
        defer { f.clean() }
        let data = Data("sample".utf8)
        f.oldPrefs.set(data, forKey: "domains.v1.queries.v1")
        f.oldPrefs.set(Data("[]".utf8), forKey: "domains.v1")
        f.oldPrefs.set("always", forKey: "networkDashboard.trafficMode")
        f.oldPrefs.set("https://old.example/", forKey: "networkDashboard.qualityTarget")
        f.oldPrefs.set(true, forKey: "networkDashboard.qualityEnabled")
        f.oldPrefs.set(false, forKey: "dnsModule.enabled")
        f.oldPrefs.set(321.0, forKey: "NSStatusItem Preferred Position Item-0")
        f.oldPrefs.set(data, forKey: "DNSViewer.AccountLocation.ipinfo.limits.v1")
        f.oldPrefs.set(data, forKey: "DNSViewer.IPLocationCache.v1")
        f.oldPrefs.set(data, forKey: "unrelated")
        f.newPrefs.set("off", forKey: "networkDashboard.trafficMode")
        f.newPrefs.set("https://new.example/", forKey: "networkDashboard.qualityTarget")
        let support = f.icons(f.old, f.support), caches = f.icons(f.old, f.caches), new = f.icons(f.new, f.support)
        try f.writeIcon("new", at: new, named: f.icon("0"))
        try f.writeIcon("old", at: support, named: f.icon("0"))
        try f.writeIcon("system cache", at: caches, named: f.icon("1"))
        try f.writeIcon("newer persistent", at: support, named: f.icon("1"))
        try f.writeIcon("cached failure", at: caches, named: f.icon("2"))
        try f.writeIcon("other", at: caches, named: "unrelated.json")
        try f.run()
        #expect(f.newPrefs.data(forKey: "domains.v1") == Data("[]".utf8))
        #expect(f.newPrefs.data(forKey: "domains.v1.queries.v1") == data)
        #expect(f.newPrefs.object(forKey: "dnsModule.enabled") as? Bool == false)
        #expect(f.newPrefs.double(forKey: "NSStatusItem Preferred Position Item-0") == 321.0)
        #expect(f.newPrefs.string(forKey: "networkDashboard.trafficMode") == "off")
        #expect(f.newPrefs.object(forKey: "networkDashboard.qualityEnabled") == nil)
        #expect(f.newPrefs.data(forKey: "NetWhisker.AccountLocation.ipinfo.limits.v1") == data)
        #expect(f.newPrefs.data(forKey: "NetWhisker.IPLocationCache.v1") == data)
        #expect(f.newPrefs.data(forKey: "unrelated") == nil)
        #expect(try String(contentsOf: new.appendingPathComponent(f.icon("0")), encoding: .utf8) == "new")
        #expect(try String(contentsOf: new.appendingPathComponent(f.icon("1")), encoding: .utf8) == "newer persistent")
        #expect(try String(contentsOf: new.appendingPathComponent(f.icon("2")), encoding: .utf8) == "cached failure")
        #expect(!FileManager.default.fileExists(atPath: new.appendingPathComponent("unrelated.json").path))
        f.newPrefs.removeObject(forKey: "domains.v1")
        try FileManager.default.removeItem(at: new.appendingPathComponent(f.icon("2")))
        try f.run()
        #expect(f.newPrefs.object(forKey: "domains.v1") == nil)
        #expect(!FileManager.default.fileExists(atPath: new.appendingPathComponent(f.icon("2")).path))
    }

    @Test func failedIconPhaseRetriesWithoutReplayingPreferences() throws {
        let f = Installation()
        defer { f.clean() }
        f.oldPrefs.set(true, forKey: "dnsModule.enabled")
        let old = f.icons(f.old, f.support), new = f.icons(f.new, f.support)
        try f.writeIcon("test", at: old, named: f.icon("a"))
        try FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: new)
        #expect(throws: (any Error).self) { try f.run() }
        #expect(f.newPrefs.bool(forKey: "dnsModule.enabled"))
        f.newPrefs.removeObject(forKey: "dnsModule.enabled")
        try FileManager.default.removeItem(at: new)
        try f.run()
        #expect(f.newPrefs.object(forKey: "dnsModule.enabled") == nil)
        #expect(try String(contentsOf: new.appendingPathComponent(f.icon("a")), encoding: .utf8) == "test")
    }

    @Test func credentialMigrationRetriesAndRespectsReplacementAndDeletion() throws {
        let f = Installation()
        defer { f.clean() }
        var entries = [LocationCredentialStore.legacyService: "synthetic-old"]
        func read(_ service: String) throws -> String? { entries[service] }
        let retained = try LocationCredentialStore.migratedCredential(for: .ipinfo, defaults: f.newPrefs,
            read: read, insert: { _ in errSecInteractionNotAllowed })
        #expect(retained == "synthetic-old")
        let current = try LocationCredentialStore.migratedCredential(for: .ipinfo, defaults: f.newPrefs,
            read: read, insert: { _ in
                entries[LocationCredentialStore.service] = "synthetic-new"
                return errSecDuplicateItem
            })
        #expect(current == "synthetic-new")
        entries[LocationCredentialStore.service] = nil
        let deleted = try LocationCredentialStore.migratedCredential(for: .ipinfo, defaults: f.newPrefs,
            read: read, insert: { _ in Issue.record("Resurrected deleted credential"); return errSecSuccess })
        #expect(deleted == nil)
    }

    @Test func deniedKeychainFailsWithoutLoggingOrFallbackToAnotherCredential() throws {
        let f = Installation()
        defer { f.clean() }
        var attempted: [String] = []
        #expect(throws: CocoaError.self) {
            try LocationCredentialStore.migratedCredential(for: .proxycheck, defaults: f.newPrefs, read: { service in
                attempted.append(service)
                throw CocoaError(.fileReadNoPermission)
            }, insert: { _ in Issue.record("Unexpected write"); return errSecSuccess })
        }
        #expect(attempted == [LocationCredentialStore.service])
    }
}
