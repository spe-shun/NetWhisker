import Foundation

enum AppLanguage: String, CaseIterable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var title: String {
        switch self {
        case .system: NSLocalizedString("跟随系统", comment: "")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    static func selected(in defaults: UserDefaults = .standard) -> Self {
        guard let id = Bundle.main.bundleIdentifier,
              let languages = defaults.persistentDomain(forName: id)?["AppleLanguages"] as? [String],
              let first = languages.first else { return .system }
        return Self(rawValue: first) ?? .system
    }

    func save(in defaults: UserDefaults = .standard) {
        if self == .system {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([rawValue], forKey: "AppleLanguages")
        }
    }
}
