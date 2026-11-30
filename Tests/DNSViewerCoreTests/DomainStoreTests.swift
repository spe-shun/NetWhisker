import Foundation
import Testing
@testable import DNSViewerCore

@MainActor
struct DomainStoreTests {
    @Test func initializesDefaultsOnceAndPreservesEmptyList() throws {
        let name = "DNSViewerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DomainStore(defaults: defaults)
        let first = try store.load()
        #expect(first.map(\.domain) == DomainStore.defaultDomains)
        #expect(try store.load() == first)
        try store.save([])
        #expect(try DomainStore(defaults: defaults).load().isEmpty)
    }

    @Test func persistsDomainIdentityAndEdits() throws {
        let name = "DNSViewerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let entries = [DomainEntry(domain: "example.com"), DomainEntry(domain: "github.com")]
        try DomainStore(defaults: defaults).save(entries)
        #expect(try DomainStore(defaults: defaults).load() == entries)
        var edited = entries
        edited[0].domain = "example.org"
        try DomainStore(defaults: defaults).save(edited)
        #expect(try DomainStore(defaults: defaults).load() == edited)
    }

    @Test func preservesUnreadableData() throws {
        let name = "DNSViewerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let data = Data("not-json".utf8)
        defaults.set(data, forKey: "domains.v1")
        #expect(throws: DomainStoreError.self) { try DomainStore(defaults: defaults).load() }
        #expect(defaults.data(forKey: "domains.v1") == data)
    }

    @Test func preservesUnexpectedPreferenceType() throws {
        let name = "DNSViewerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("unexpected string", forKey: "domains.v1")
        #expect(throws: DomainStoreError.self) { try DomainStore(defaults: defaults).load() }
        #expect(defaults.string(forKey: "domains.v1") == "unexpected string")
    }

    @Test func rejectsDuplicateStoredIDsAndDomains() throws {
        let name = "DNSViewerTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = DomainStore(defaults: defaults)
        let entry = DomainEntry(domain: "example.com")
        try store.save([entry, entry])
        #expect(throws: DomainStoreError.self) { try store.load() }
        try store.save([entry, DomainEntry(domain: "example.com")])
        #expect(throws: DomainStoreError.self) { try store.load() }
    }

    @Test(arguments: ["https://example.com", "example.com/path", "example.com:53", "example..com", "-example.com", "example-.com", "127.0.0.1", "localhost", "", "例子.中国", String(repeating: "a", count: 64) + ".com"])
    func rejectsMalformedDomains(_ domain: String) {
        #expect(throws: DomainStoreError.self) { try DomainValidation.normalize(domain) }
    }

    @Test func normalizesAndAcceptsPunycode() throws {
        #expect(try DomainValidation.normalize("  EXAMPLE.COM.\n") == "example.com")
        #expect(try DomainValidation.normalize("xn--fsqu00a.xn--fiqs8s") == "xn--fsqu00a.xn--fiqs8s")
    }
}
