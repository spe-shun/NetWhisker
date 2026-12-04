import Darwin
import Foundation
import OSLog

/// Imports only the data written by DNS Viewer. The login item, network configuration
/// and credentials are deliberately outside the preferences domain migration.
public enum LegacyInstallationMigration {
    static let oldBundleID = "com.speshun.dns-viewer"
    static let newBundleID = "com.speshun.netwhisker"
    private static let preferencesDone = "migration.dnsViewer.preferences.v1"
    private static let iconsDone = "migration.dnsViewer.icons.v1"
    private static let importedIcons = "migration.dnsViewer.partialIconFiles.v1"

    public static func prepare() {
        guard Bundle.main.bundleIdentifier == newBundleID else { return }
        let manager = FileManager.default
        guard let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        do {
            try migrate(from: oldBundleID, to: newBundleID, support: support, caches: caches)
        } catch {
            Logger(subsystem: newBundleID, category: "migration").error("Legacy migration is incomplete and will retry on next launch.")
        }
    }

    static func destinationDefaults(for domain: String, applicationDomain: String? = Bundle.main.bundleIdentifier) throws -> UserDefaults {
        // Foundation rejects a suite whose name equals the application's own domain.
        if domain == applicationDomain { return .standard }
        guard let defaults = UserDefaults(suiteName: domain) else { throw CocoaError(.fileWriteUnknown) }
        return defaults
    }

    static func migrate(from oldDomain: String, to newDomain: String, support: URL, caches: URL) throws {
        let defaults = try destinationDefaults(for: newDomain)
        if defaults.bool(forKey: preferencesDone) && defaults.bool(forKey: iconsDone) { return }

        // Concurrent launches share one preferences and icon migration.
        let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent(newDomain + ".migration.lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(fd, LOCK_UN) }

        guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
        if !defaults.bool(forKey: preferencesDone) {
            try migratePreferences(from: oldDomain, to: newDomain)
        }
        if !defaults.bool(forKey: iconsDone) {
            let destination = support.appendingPathComponent(newDomain + "/site-icons", isDirectory: true)
            let sources = [support, caches].map { $0.appendingPathComponent(oldDomain + "/site-icons", isDirectory: true) }
            try migrateIcons(from: sources, to: destination, defaults: defaults)
        }
    }

    private static func migratePreferences(from oldDomain: String, to newDomain: String) throws {
        let user = kCFPreferencesCurrentUser
        let host = kCFPreferencesAnyHost
        guard CFPreferencesSynchronize(oldDomain as CFString, user, host),
              CFPreferencesSynchronize(newDomain as CFString, user, host) else { throw CocoaError(.fileReadUnknown) }
        let old = CFPreferencesCopyMultiple(nil, oldDomain as CFString, user, host) as? [String: Any] ?? [:]
        let current = CFPreferencesCopyMultiple(nil, newDomain as CFString, user, host) as? [String: Any] ?? [:]
        let unchanged = ["domains.v1", "domains.v1.queries.v1", "dnsModule.enabled", "networkDashboard.environmentEnabled",
                         "networkDashboard.trafficMode", "networkDashboard.qualityTarget", "networkDashboard.qualityEnabled",
                         "NSWindow Frame NetworkManagement", "NSStatusItem Preferred Position Item-0"]
        var mapping = Dictionary(uniqueKeysWithValues: unchanged.map { ($0, $0) })
        var cacheKeys = ["IPLocationCache.v1", "IPLocationRateLimit.v1"]
        for provider in LocationAccountProvider.allCases {
            cacheKeys += ["AccountLocation.\(provider.rawValue).cache.v1", "AccountLocation.\(provider.rawValue).limits.v1"]
        }
        for key in cacheKeys { mapping["DNSViewer." + key] = "NetWhisker." + key }

        var updates: [String: Any] = [preferencesDone: true]
        for (source, destination) in mapping where current[destination] == nil {
            updates[destination] = old[source]
        }
        // An old opt-in only authorizes probes to the exact target it belonged to.
        if current[QualityTargetPreferences.listKey] != nil {
            updates.removeValue(forKey: QualityTargetPreferences.legacyKey)
            updates.removeValue(forKey: "networkDashboard.qualityEnabled")
        } else if let target = current["networkDashboard.qualityTarget"] as? String,
           target != old["networkDashboard.qualityTarget"] as? String {
            updates.removeValue(forKey: "networkDashboard.qualityEnabled")
        }
        CFPreferencesSetMultiple(updates as CFDictionary, nil, newDomain as CFString, user, host)
        guard CFPreferencesSynchronize(newDomain as CFString, user, host) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func migrateIcons(from sources: [URL], to destination: URL, defaults: UserDefaults) throws {
        let manager = FileManager.default
        var handled = Set(defaults.stringArray(forKey: importedIcons) ?? [])
        do {
            for source in sources {
                let files: [URL]
                do {
                    files = try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    continue
                }
                for file in files {
                    let name = file.lastPathComponent
                    let digest = file.deletingPathExtension().lastPathComponent
                    guard file.pathExtension == "json", digest.count == 64,
                          digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                          !handled.contains(name) else { continue }
                    let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else { continue }
                    try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                    let output = destination.appendingPathComponent(name)
                    if !manager.fileExists(atPath: output.path) {
                        let staging = destination.appendingPathComponent(".migration-" + UUID().uuidString)
                        defer { try? manager.removeItem(at: staging) }
                        try manager.copyItem(at: file, to: staging)
                        // Publish only a completed copy and never replace a concurrently refreshed icon.
                        if link(staging.path, output.path) != 0 && errno != EEXIST {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                    }
                    handled.insert(name)
                }
            }
        } catch {
            defaults.set(Array(handled), forKey: importedIcons)
            _ = defaults.synchronize()
            throw error
        }
        defaults.set(true, forKey: iconsDone)
        defaults.removeObject(forKey: importedIcons)
        guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
    }
}
