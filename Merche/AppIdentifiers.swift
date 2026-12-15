import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AppIdentifiers: Codable, Equatable {
    private enum CodingKeys: String, CodingKey {
        case name = "nombre"
        case version
        case system = "sistema"
        case systemVersion = "versionSistema"
        case sdk
        case customUserAgent = "agentePersonalizado"
    }

    static let eceName = "mycar-store-ece"
    var name = Self.eceName
    var version = "1.68.0"
    var system = "android"
    var systemVersion = "15"
    var sdk = "4.10.0"
    var customUserAgent = ""

    var defaultUserAgent: String { "\(name) v\(version), \(system) \(systemVersion), SDK \(sdk)" }
    var userAgent: String { customUserAgent.isEmpty ? defaultUserAgent : customUserAgent }

    // Use these strings only as HTTP header values. Header names are fixed.
    var isValid: Bool {
        [name, version, system, systemVersion, sdk, userAgent].allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 512 && $0 == $0.trimmingCharacters(in: .whitespaces)
                && $0.utf8.allSatisfy { (32...126).contains($0) }
        }
    }

    private static let key = "identificadoresApp"
    static func read(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return Self() }
        return value
    }

    func save(in defaults: UserDefaults) {
        guard isValid, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

extension URLRequest {
    init(url: URL, sessionID: UUID, identifiers app: AppIdentifiers) {
        self.init(url: url)
        setValue(sessionID.uuidString, forHTTPHeaderField: "X-SessionId")
        setValue(app.userAgent, forHTTPHeaderField: "User-Agent")
        setValue(app.system, forHTTPHeaderField: "ris-os-name")
        setValue(app.systemVersion, forHTTPHeaderField: "ris-os-version")
        setValue(app.sdk, forHTTPHeaderField: "ris-sdk-version")
    }
}
