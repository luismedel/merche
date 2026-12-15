#if os(Linux)
import Foundation

// Folder and sandbox APIs that Foundation only provides on Apple platforms.
extension URL {
    /// `$XDG_DATA_HOME`, or `~/.local/share`.
    static var applicationSupportDirectory: URL { xdg("XDG_DATA_HOME", default: ".local/share") }

    /// `$XDG_CACHE_HOME`, or `~/.cache`.
    static var cachesDirectory: URL { xdg("XDG_CACHE_HOME", default: ".cache") }

    private static func xdg(_ variable: String, default relative: String) -> URL {
        if let value = ProcessInfo.processInfo.environment[variable], value.hasPrefix("/") {
            return URL(filePath: value, directoryHint: .isDirectory)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: relative, directoryHint: .isDirectory)
    }

    /// Linux apps aren't sandboxed, so there's no security scope to enter.
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}

extension Locale {
    /// The user's languages from the environment, in gettext's order of precedence:
    /// `LANGUAGE` (a colon-separated list), then `LC_ALL`, `LC_MESSAGES` and `LANG`.
    /// `Locale.preferredLanguages` on Linux ignores these variables.
    static var environmentLanguages: [String] {
        environmentLanguages(ProcessInfo.processInfo.environment)
    }

    static func environmentLanguages(_ environment: [String: String]) -> [String] {
        // Like gettext, ignore LANGUAGE when the locale is C or POSIX.
        let locale = ["LC_ALL", "LC_MESSAGES", "LANG"].lazy.compactMap { environment[$0] }.first { !$0.isEmpty }
        let identifiers = locale.map { ["C", "POSIX"].contains(identifier($0)) } == true ? [] :
            (environment["LANGUAGE"] ?? "").split(separator: ":").map(String.init)
        return (identifiers + [locale].compactMap { $0 })
            .map(identifier)
            .filter { !$0.isEmpty && $0 != "C" && $0 != "POSIX" }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The user's two-letter region, such as `ES` for `es_ES.UTF-8`. Desktops such as KDE
    /// set the regional categories separately from the language, for example `LANG=en_US`
    /// with `LC_ADDRESS=es_ES`, so prefer those categories and fall back to `LANG`.
    static var environmentRegion: String? { environmentRegion(ProcessInfo.processInfo.environment) }

    static func environmentRegion(_ environment: [String: String]) -> String? {
        let categories = ["LC_ALL", "LC_ADDRESS", "LC_TELEPHONE", "LC_MONETARY", "LC_MEASUREMENT", "LC_PAPER", "LC_TIME", "LANG"]
        return categories.lazy.compactMap { environment[$0] }.compactMap { locale -> String? in
            guard let region = identifier(locale).split(separator: "-").dropFirst().first,
                  region.count == 2, region.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return nil }
            return String(region)
        }.first
    }

    /// The locale of the interface messages, from `LC_ALL`, `LC_MESSAGES` or `LANG`, such as
    /// `en_US` for `en_US.utf8`. Like the language tag on macOS, its region can differ from
    /// the regional settings in `environmentRegion`.
    static var environmentLocale: Locale { environmentLocale(ProcessInfo.processInfo.environment) }

    static func environmentLocale(_ environment: [String: String]) -> Locale {
        let tag = ["LC_ALL", "LC_MESSAGES", "LANG"].lazy.compactMap { environment[$0] }.map(identifier)
            .first { !$0.isEmpty && $0 != "C" && $0 != "POSIX" }
        // Without a locale, fall back to the first LANGUAGE entry, then Spanish as on macOS.
        return Locale(identifier: tag ?? environmentLanguages(environment).first ?? "es")
    }

    /// Converts `es_ES.UTF-8@euro` to `es-ES`.
    private static func identifier(_ value: String) -> String {
        String(value.prefix { $0 != "." && $0 != "@" }).replacingOccurrences(of: "_", with: "-")
    }
}

/// The subset of `os.OSAllocatedUnfairLock` that Merche uses.
final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private var state: State
    private let lock = NSLock()

    init(initialState: State) { state = initialState }

    func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}
#endif
