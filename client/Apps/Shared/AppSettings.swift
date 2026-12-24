import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zh
    case en

    var id: String { rawValue }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let fontScaleOptions: [Double] = [0.9, 1.0, 1.15, 1.3]

    private enum Keys {
        static let theme = "pi.settings.theme"
        static let language = "pi.settings.language"
        static let fontScale = "pi.settings.fontScale"
        static let showThinking = "pi.settings.showThinking"
    }

    @Published var theme: AppTheme {
        didSet { defaults.set(theme.rawValue, forKey: Keys.theme) }
    }

    @Published var language: AppLanguage {
        didSet { defaults.set(language.rawValue, forKey: Keys.language) }
    }

    @Published var fontScale: Double {
        didSet { defaults.set(fontScale, forKey: Keys.fontScale) }
    }

    @Published var showThinking: Bool {
        didSet { defaults.set(showThinking, forKey: Keys.showThinking) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.theme = AppTheme(rawValue: defaults.string(forKey: Keys.theme) ?? "") ?? .system
        self.language = AppLanguage(rawValue: defaults.string(forKey: Keys.language) ?? "") ?? .system
        let storedScale = defaults.object(forKey: Keys.fontScale) as? Double ?? 1.0
        self.fontScale = min(max(storedScale, 0.85), 1.4)
        self.showThinking = defaults.object(forKey: Keys.showThinking) as? Bool ?? true
    }

    var effectiveLanguage: String {
        switch language {
        case .zh:
            return "zh"
        case .en:
            return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.lowercased().hasPrefix("zh") ? "zh" : "en"
        }
    }

    var isChinese: Bool { effectiveLanguage == "zh" }

    func t(_ key: String) -> String {
        L10n.string(key, language: effectiveLanguage)
    }

    func themeTitle(_ value: AppTheme) -> String {
        switch value {
        case .system: return t("theme.system")
        case .light: return t("theme.light")
        case .dark: return t("theme.dark")
        }
    }

    func languageTitle(_ value: AppLanguage) -> String {
        switch value {
        case .system: return t("language.system")
        case .zh: return t("language.zh")
        case .en: return t("language.en")
        }
    }

    func fontScaleTitle(_ value: Double) -> String {
        switch value {
        case ..<0.95: return t("font.small")
        case ..<1.05: return t("font.standard")
        case ..<1.22: return t("font.large")
        default: return t("font.xlarge")
        }
    }

    var dynamicTypeSize: DynamicTypeSize {
        switch fontScale {
        case ..<0.95: return .small
        case ..<1.05: return .large
        case ..<1.22: return .xLarge
        default: return .xxLarge
        }
    }
}
