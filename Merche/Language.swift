import Foundation
import Observation
#if canImport(os)
import os
#endif

enum Language: String, CaseIterable {
    case es, en, fr, pt, ca, de

    var name: String {
        switch self {
        case .es: "Español"
        case .en: "English"
        case .fr: "Français"
        case .pt: "Português"
        case .ca: "Català"
        case .de: "Deutsch"
        }
    }

    static func preferred(_ languages: [String]) -> Self {
        for identifier in languages {
            if let code = Locale.Language(identifier: identifier).languageCode?.identifier,
               let language = Self(rawValue: code) { return language }
        }
        return .es
    }

    var locale: Locale {
        switch self {
        case .es: Locale(identifier: "es_ES")
        case .en: Locale(identifier: "en_GB")
        case .fr: Locale(identifier: "fr_FR")
        case .pt: Locale(identifier: "pt_PT")
        case .ca: Locale(identifier: "ca_ES")
        case .de: Locale(identifier: "de_DE")
        }
    }

    private static let resources = Dictionary(uniqueKeysWithValues: allCases.compactMap { language -> (Self, Bundle)? in
        guard let path = Bundle.resources.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return nil }
        return (language, bundle)
    })

    func text(_ key: String) -> String {
        Self.resources[self]?.localizedString(forKey: key, value: key, table: nil) ?? key
    }

    static var current: Self { LanguagePreferences.shared.active }

    /// The locale that service requests report in X-Locale.
    static var systemLocale: Locale {
        #if os(Linux)
        // Linux Foundation reports en_001, which the service rejects with HTTP 400.
        Locale.environmentLocale
        #else
        .autoupdatingCurrent
        #endif
    }

    /// The user's region, such as `ES`.
    static var systemRegion: String? {
        #if os(Linux)
        // Linux Foundation reports the region as 001. See Linux/Shims/Foundation.swift.
        Locale.environmentRegion
        #else
        Locale.current.region?.identifier
        #endif
    }

    /// The user's languages in order of preference.
    static var systemLanguages: [String] {
        #if os(Linux)
        // Linux Foundation ignores the locale environment. See Linux/Shims/Foundation.swift.
        Locale.environmentLanguages
        #else
        Locale.preferredLanguages
        #endif
    }
}

// Views observe language changes while telemetry and error handlers read the language
// on other queues. Switching languages preserves the windows and the session.
@Observable
final class LanguagePreferences {
    #if os(Linux)
    // The Linux demo replaces it with one that keeps its choice in the demo's preferences.
    nonisolated(unsafe) static var shared = LanguagePreferences()
    #else
    static let shared = LanguagePreferences()
    #endif
    private let defaults: UserDefaults
    private let key: String
    private let language: OSAllocatedUnfairLock<Language>
    private(set) var system: Language
    var selection: Language? {
        didSet {
            defaults.set(selection?.rawValue, forKey: key)
            update()
        }
    }

    init(defaults: UserDefaults = .standard, key: String = "idioma", preferredLanguages: [String] = Language.systemLanguages) {
        let system = Language.preferred(preferredLanguages)
        let selection = defaults.string(forKey: key).flatMap(Language.init(rawValue:))
        self.defaults = defaults
        self.key = key
        self.system = system
        self.selection = selection
        language = OSAllocatedUnfairLock(initialState: selection ?? system)
    }

    var active: Language {
        access(keyPath: \.active)
        return language.withLock { $0 }
    }

    func updateSystemLanguage(_ preferredLanguages: [String] = Language.systemLanguages) {
        system = Language.preferred(preferredLanguages)
        update()
    }

    private func update() {
        let newValue = selection ?? system
        guard active != newValue else { return }
        withMutation(keyPath: \.active) { language.withLock { $0 = newValue } }
    }
}

func tr(_ key: String) -> String {
    Language.current.text(key)
}

// Treat arguments as data. Only the key determines the localized format string.
func tr(_ key: String, _ values: CustomStringConvertible...) -> String {
    String(format: tr(key), arguments: values.map(\.description))
}
