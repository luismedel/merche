import Foundation
#if canImport(Security)
import Security
#endif

struct SavedSession: Codable {
    private enum CodingKeys: String, CodingKey {
        case clientID = "cliente"
        case sessionID = "idSesion"
        case tokens
        case expiresAt = "vence"
        case subject = "sujeto"
    }

    let clientID: String
    let sessionID: UUID
    var tokens: MercedesCredential.Tokens
    var expiresAt: Date?
    // Older sessions remain valid even if they lack an OpenID subject.
    var subject: String?

    mutating func renew(with refreshedTokens: MercedesCredential.Tokens) {
        let previous = tokens
        tokens = refreshedTokens
        tokens.refresh_token = refreshedTokens.refresh_token ?? previous.refresh_token
        tokens.scope = refreshedTokens.scope ?? previous.scope
        subject = refreshedTokens.identity["sub"]?.text ?? subject
        expiresAt = refreshedTokens.expires_in.map { Date().addingTimeInterval($0) }
    }
}

struct MercedesKeychain {
    var service = "com.merche.oauth"
    // Keep the original item's name and format. Each new sign-in gets a separate key.
    var account = "Mercedes me"

    func forAccount(_ id: String) -> Self { Self(service: service, account: id) }
#if canImport(Security)

    func accounts() throws -> [String] {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecMatchLimit as String: kSecMatchLimitAll,
                                kSecReturnAttributes as String: true]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw IdentityError.keychain }
        return items.compactMap { item -> (String, Date)? in
            guard let id = item[kSecAttrAccount as String] as? String else { return nil }
            return (id, item[kSecAttrCreationDate as String] as? Date ?? .distantPast)
        }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() throws -> SavedSession? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let saved = try? JSONDecoder().decode(SavedSession.self, from: data) else { throw IdentityError.keychain }
        return saved
    }

    func save(_ session: SavedSession) throws {
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(session),
                                     kSecAttrGeneric as String: Data(session.sessionID.uuidString.utf8)]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(values) { _, newValue in newValue }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw IdentityError.keychain }
    }

    // An in-flight refresh can update only the session that started it.
    func update(_ session: SavedSession) throws {
        var q = query
        q[kSecAttrGeneric as String] = Data(session.sessionID.uuidString.utf8)
        let values = [kSecValueData as String: try JSONEncoder().encode(session)]
        let status = SecItemUpdate(q as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound { throw CancellationError() }
        guard status == errSecSuccess else { throw IdentityError.keychain }
    }

    func delete(sessionID: UUID? = nil) throws {
        var q = query
        if let sessionID { q[kSecAttrGeneric as String] = Data(sessionID.uuidString.utf8) }
        let status = SecItemDelete(q as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw IdentityError.keychain }
    }
#endif
}
