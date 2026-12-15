#if !canImport(Security)
import CSecret
import Foundation

// Linux implementation of MercedesKeychain's storage, using the Secret Service
// (GNOME Keyring, KWallet) through libsecret. It mirrors the macOS Keychain items:
// `service` and `account` identify an item, `session` plays the role of
// kSecAttrGeneric, and `created` replaces kSecAttrCreationDate.
extension MercedesKeychain {
    /// Keeps every session in memory instead of the Secret Service, for MERCHE_DEMO:
    /// the demo never reads or writes the user's keyring.
    static func useMemoryStorage(_ enabled: Bool = true) { SecretStorage.inMemory = enabled }

    /// Calls made to the Secret Service, so tests can check that the demo makes none.
    static var secretServiceCalls: Int { SecretStorage.calls.withLock { $0 } }

    /// Tests run this between finding a session and writing its refreshed tokens.
    nonisolated(unsafe) static var afterUpdateLookup: (() -> Void)?

    func accounts() throws -> [String] {
        try SecretStorage.search(["service": service]).compactMap { item -> (String, Double)? in
            guard let id = item["account"] else { return nil }
            return (id, item["created"].flatMap(Double.init) ?? 0)
        }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
    }

    private var query: [String: String] { ["service": service, "account": account] }

    func read() throws -> SavedSession? {
        guard let secret = try SecretStorage.lookup(query) else { return nil }
        guard let saved = try? JSONDecoder().decode(SavedSession.self, from: Data(secret.utf8)) else { throw IdentityError.keychain }
        return saved
    }

    func save(_ session: SavedSession) throws {
        let existing = try SecretStorage.search(query)
        var attributes = query
        attributes["session"] = session.sessionID.uuidString
        attributes["created"] = existing.compactMap { $0["created"] }.first ?? String(Date().timeIntervalSince1970)
        try SecretStorage.store(attributes, label: "Merche · \(account)", secret: try encode(session))
        // Store first, then remove items left from an earlier session.
        for item in existing where item["session"] != attributes["session"] {
            var old = query
            old["session"] = item["session"]
            try clear(old)
        }
    }

    // An in-flight refresh can update only the session that started it. It replaces the
    // secret of the item it found, so if sign-out deletes that item first, the refresh
    // fails instead of storing the session again.
    func update(_ session: SavedSession) throws {
        var attributes = query
        attributes["session"] = session.sessionID.uuidString
        guard try SecretStorage.replace(attributes, secret: try encode(session), afterLookup: Self.afterUpdateLookup) else {
            throw CancellationError()
        }
    }

    func delete(sessionID: UUID? = nil) throws {
        var attributes = query
        if let sessionID { attributes["session"] = sessionID.uuidString }
        try clear(attributes)
    }

    /// The Secret Service deletes only unlocked items, and leaves those in a locked collection
    /// without an error. Check that none remain, so sign-out never pretends to succeed.
    private func clear(_ attributes: [String: String]) throws {
        try SecretStorage.clear(attributes)
        guard try SecretStorage.search(attributes).isEmpty else { throw KeyringLocked() }
    }

    private func encode(_ session: SavedSession) throws -> String {
        String(decoding: try JSONEncoder().encode(session), as: UTF8.self)
    }
}

/// A session stayed in the keyring because its collection is locked.
struct KeyringLocked: LocalizedError {
    var errorDescription: String? { tr("El llavero está bloqueado. Desbloquéalo y vuelve a intentarlo.") }
}

/// Thin wrapper over libsecret's synchronous API, or an in-memory store for the demo.
private enum SecretStorage {
    nonisolated(unsafe) static var inMemory = false
    private static let memory = OSAllocatedUnfairLock<[(attributes: [String: String], secret: String)]>(initialState: [])
    static let calls = OSAllocatedUnfairLock(initialState: 0)

    private static func matches(_ item: [String: String], _ query: [String: String]) -> Bool {
        query.allSatisfy { item[$0.key] == $0.value }
    }

    private static func counted() { calls.withLock { $0 += 1 } }

    nonisolated(unsafe) static let schema: UnsafeMutablePointer<SecretSchema> = {
        let types = g_hash_table_new(g_str_hash, g_str_equal)
        for name in ["service", "account", "session", "created"] {
            // SECRET_SCHEMA_ATTRIBUTE_STRING is 0, stored as a NULL pointer.
            g_hash_table_insert(types, UnsafeMutableRawPointer(g_strdup(name)), nil)
        }
        return secret_schema_newv("com.merche.oauth", SECRET_SCHEMA_NONE, types)
    }()

    private static func table(_ values: [String: String]) -> OpaquePointer {
        let table = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free)!
        for (key, value) in values {
            g_hash_table_insert(table, UnsafeMutableRawPointer(g_strdup(key)), UnsafeMutableRawPointer(g_strdup(value)))
        }
        return table
    }

    private static func check(_ error: UnsafeMutablePointer<GError>?) throws {
        guard let error else { return }
        g_error_free(error)
        throw IdentityError.keychain
    }

    static func lookup(_ attributes: [String: String]) throws -> String? {
        if inMemory { return memory.withLock { $0.first { matches($0.attributes, attributes) }?.secret } }
        counted()
        let query = table(attributes)
        defer { g_hash_table_unref(query) }
        var error: UnsafeMutablePointer<GError>?
        let secret = secret_password_lookupv_sync(schema, query, nil, &error)
        try check(error)
        guard let secret else { return nil }
        defer { secret_password_free(secret) }
        return String(cString: secret)
    }

    static func store(_ attributes: [String: String], label: String, secret: String) throws {
        if inMemory {
            return memory.withLock { items in
                items.removeAll { $0.attributes == attributes }
                items.append((attributes, secret))
            }
        }
        counted()
        let values = table(attributes)
        defer { g_hash_table_unref(values) }
        var error: UnsafeMutablePointer<GError>?
        let stored = secret_password_storev_sync(schema, values, nil, label, secret, nil, &error)
        try check(error)
        guard stored != 0 else { throw IdentityError.keychain }
    }

    static func clear(_ attributes: [String: String]) throws {
        if inMemory { return memory.withLock { $0.removeAll { matches($0.attributes, attributes) } } }
        counted()
        let query = table(attributes)
        defer { g_hash_table_unref(query) }
        var error: UnsafeMutablePointer<GError>?
        _ = secret_password_clearv_sync(schema, query, nil, &error)
        try check(error)
    }

    /// Returns the attributes of every matching item.
    static func search(_ attributes: [String: String]) throws -> [[String: String]] {
        if inMemory { return memory.withLock { $0.filter { matches($0.attributes, attributes) }.map(\.attributes) } }
        counted()
        let query = table(attributes)
        defer { g_hash_table_unref(query) }
        var error: UnsafeMutablePointer<GError>?
        let list = secret_password_searchv_sync(schema, query, SECRET_SEARCH_ALL, nil, &error)
        try check(error)
        defer { g_list_free_full(list, g_object_unref) }
        var items: [[String: String]] = []
        for index in 0..<g_list_length(list) {
            if let item = g_list_nth_data(list, index), let found = secret_retrievable_get_attributes(OpaquePointer(item)) {
                var values: [String: String] = [:]
                for name in ["service", "account", "session", "created"] {
                    if let value = g_hash_table_lookup(found, name) {
                        values[name] = String(cString: value.assumingMemoryBound(to: CChar.self))
                    }
                }
                g_hash_table_unref(found)
                items.append(values)
            }
        }
        return items
    }

    /// Replaces the secret of the first item that matches `attributes`, without creating one.
    /// Returns false when there's no such item, including when it's deleted after the lookup.
    static func replace(_ attributes: [String: String], secret: String, afterLookup: (() -> Void)?) throws -> Bool {
        if inMemory {
            guard try !search(attributes).isEmpty else { return false }
            afterLookup?()
            return memory.withLock { items in
                guard let index = items.firstIndex(where: { matches($0.attributes, attributes) }) else { return false }
                items[index].secret = secret
                return true
            }
        }
        counted()
        var error: UnsafeMutablePointer<GError>?
        let service = secret_service_get_sync(SECRET_SERVICE_OPEN_SESSION, nil, &error)
        try check(error)
        guard let service else { throw IdentityError.keychain }
        defer { g_object_unref(UnsafeMutableRawPointer(service)) }
        let query = table(attributes)
        defer { g_hash_table_unref(query) }
        let list = secret_service_search_sync(service, schema, query, SecretSearchFlags(rawValue: SECRET_SEARCH_UNLOCK.rawValue),
                                              nil, &error)
        try check(error)
        defer { g_list_free_full(list, g_object_unref) }
        guard let item = g_list_nth_data(list, 0) else { return false }
        afterLookup?()
        let value = secret_value_new(secret, -1, "text/plain")
        defer { secret_value_unref(UnsafeMutableRawPointer(value)) }
        guard secret_item_set_secret_sync(item.assumingMemoryBound(to: SecretItem.self), value, nil, &error) == 0 else { return true }
        if let error { g_error_free(error) }
        // The item may have been deleted since the search, by sign-out. Otherwise it's an error.
        guard try !search(attributes).isEmpty else { return false }
        throw IdentityError.keychain
    }
}
#endif
