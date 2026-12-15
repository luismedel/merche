#if canImport(AppKit)
import AppKit
#endif
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Security)
import Security
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum IdentityError: LocalizedError {
    case clientID, callback, rejected, unsupportedPermission, exchangeRequest, expired, browser, random, keychain, refresh
    var errorDescription: String? {
        switch self {
        case .clientID: tr("No se pudo preparar el inicio de sesión.")
        case .callback: tr("No se pudo validar la respuesta de inicio de sesión.")
        case .rejected: tr("Mercedes-Benz no autorizó el acceso solicitado.")
        case .unsupportedPermission: tr("Mercedes-Benz no admite el permiso solicitado para esta app.")
        case .exchangeRequest: tr("Mercedes-Benz no pudo completar el inicio de sesión. Vuelve a intentarlo.")
        case .expired: tr("La sesión ha caducado. Vuelve a iniciar sesión con Mercedes me.")
        case .browser: tr("macOS no pudo abrir el inicio de sesión.")
        case .refresh: tr("No se pudo renovar la sesión con Mercedes me.")
        case .keychain: tr("No se pudo acceder a la sesión en el llavero de macOS.")
        case .random: tr("No se pudo preparar una sesión segura.")
        }
    }
}

struct MercedesAuthRequest {
    static let callback = URL(string: "rismycar://login-callback")!

    let sessionID = UUID()
    let clientID: String
    let permissions: String
    let status: String
    let verifier: String

    init(clientID: String = "62778dc4-1de3-44f4-af95-115f06a3a008", permissions: String = "openid offline_access") throws {
        self.clientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.permissions = permissions.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !self.clientID.isEmpty else { throw IdentityError.clientID }
        status = try Self.randomness()
        verifier = try Self.randomness()
    }

    private static func randomness() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw IdentityError.random }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    var authorization: URL {
        var items = [
            URLQueryItem(name: "client_id", value: clientID), .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.callback.absoluteString), .init(name: "state", value: status),
            .init(name: "code_challenge", value: Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            .init(name: "code_challenge_method", value: "S256")
        ]
        if !permissions.isEmpty { items.append(.init(name: "scope", value: permissions)) }
        if permissions.split(separator: " ").contains("offline_access") {
            items.append(.init(name: "prompt", value: "consent"))
        }
        return URL(string: "https://id.mercedes-benz.com/as/authorization.oauth2")!.appending(queryItems: items)
    }

    var browserRequest: URLRequest {
        var request = URLRequest(url: authorization)
        if #available(macOS 14.4, *) {
            request.setValue(sessionID.uuidString, forHTTPHeaderField: "X-SessionId")
        }
        return request
    }

    static func authorize(fetchCode: (Self) async throws -> String) async throws -> (Self, String) {
        // Only interactive sign-in requests additional profile access. Refreshes preserve
        // the existing permissions. Each attempt uses a new state and verifier.
        for permissions in ["openid offline_access profile email phone address", "openid offline_access", "openid"] {
            try Task.checkCancellation()
            let request = try Self(permissions: permissions)
            do { return (request, try await fetchCode(request)) }
            catch IdentityError.unsupportedPermission { continue }
        }
        throw IdentityError.unsupportedPermission
    }

    func code(from url: URL) throws -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw IdentityError.callback }
        // Mercedes me appends the literal "#." marker even when returning invalid_scope.
        // Any other fragment invalidates the callback URL.
        if c.percentEncodedFragment == "." { c.fragment = nil }
        let items = c.queryItems ?? []
        c.query = nil
        guard c.string == Self.callback.absoluteString, items.filter({ $0.name == "state" }).map(\.value) == [status] else { throw IdentityError.callback }
        let errors = items.filter { $0.name == "error" }
        let codes = items.filter { $0.name == "code" }
        guard errors.count <= 1, errors.isEmpty || codes.isEmpty else { throw IdentityError.callback }
        if errors.map(\.value) == ["invalid_scope"] { throw IdentityError.unsupportedPermission }
        if !errors.isEmpty { throw IdentityError.rejected }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else { throw IdentityError.callback }
        return code
    }

    func exchange(_ code: String, session: URLSession, log: RequestLog,
                  keychain: MercedesKeychain? = nil, preferences: UserDefaults? = nil) async throws -> MercedesCredential {
        let tokens = try await MercedesCredential.requestTokens([
            "grant_type": "authorization_code", "code": code, "client_id": clientID,
            "redirect_uri": Self.callback.absoluteString, "code_verifier": verifier
        ], sessionID: sessionID, session: session, log: log, preferences: preferences)
        try Task.checkCancellation()
        let saved = SavedSession(clientID: clientID, sessionID: sessionID, tokens: tokens,
                                     expiresAt: tokens.expires_in.map { Date().addingTimeInterval($0) },
                                     subject: tokens.identity["sub"]?.text)
        try keychain?.save(saved)
        return MercedesCredential(saved, session: session, log: log, keychain: keychain, preferences: preferences)
    }
}

actor MercedesCredential {
    struct Tokens: Codable {
        let access_token: String
        let token_type: String
        let expires_in: TimeInterval?
        var refresh_token: String?
        var scope: String?
        // Keep the exchanged profile in memory only. Never persist the id_token.
        var identity: [String: JSONValue] = [:]
        private enum CodingKeys: String, CodingKey { case access_token, token_type, expires_in, refresh_token, scope }
    }
    private var saved: SavedSession
    private var refreshTask: Task<String, Error>?
    private let session: URLSession
    private let log: RequestLog
    private let keychain: MercedesKeychain?
    private let preferences: UserDefaults?

    init(_ saved: SavedSession, session: URLSession, log: RequestLog, keychain: MercedesKeychain?,
         preferences: UserDefaults? = nil) {
        self.saved = saved
        self.session = session
        self.log = log
        self.keychain = keychain
        self.preferences = preferences
    }

    func sessionData() -> SessionData {
        SessionData(expiresAt: saved.expiresAt, refreshable: saved.tokens.refresh_token != nil,
                    permissions: saved.tokens.scope, subject: saved.subject, identity: saved.tokens.identity)
    }

    func access(afterRejection rejected: String? = nil) async throws -> String {
        if let refreshTask { return try await refreshTask.value }
        let refreshToken = saved.tokens.refresh_token
        let margin: TimeInterval = refreshToken == nil ? 0 : 15
        if rejected != saved.tokens.access_token, saved.expiresAt.map({ $0.timeIntervalSinceNow > margin }) ?? true {
            return saved.tokens.access_token
        }
        guard let refreshToken else { throw IdentityError.expired }
        let task = Task {
            defer { refreshTask = nil }
            let refreshedTokens = try await Self.requestTokens(["grant_type": "refresh_token", "client_id": saved.clientID,
                                                                "refresh_token": refreshToken], sessionID: saved.sessionID,
                                                               session: session, log: log, preferences: preferences)
            if let previous = saved.subject, let subject = refreshedTokens.identity["sub"]?.text,
               previous != subject { throw IdentityError.refresh }
            saved.renew(with: refreshedTokens)
            try keychain?.update(saved)
            return refreshedTokens.access_token
        }
        refreshTask = task
        return try await task.value
    }

    static func requestTokens(_ fields: [String: String], sessionID: UUID, session: URLSession, log: RequestLog,
                              preferences: UserDefaults?) async throws -> Tokens {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed)! }
        let app = preferences.map(AppIdentifiers.read) ?? AppIdentifiers()
        var req = URLRequest(url: URL(string: "https://id.mercedes-benz.com/as/token.oauth2")!, sessionID: sessionID, identifiers: app)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = Data(fields.sorted { $0.key < $1.key }.map { escape($0.key) + "=" + escape($0.value) }.joined(separator: "&").utf8)
        let refresh = fields["grant_type"] == "refresh_token"
        return try await log.http(refresh ? .refresh : .tokenExchange, req, session: session, successStatus: { (tokens: Tokens) in
            if refresh { return tr("Sesión renovada") }
            return tokens.refresh_token == nil ? tr("Acceso sin renovación") : tr("Acceso con renovación")
        }) { data, resp in
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  var t = try? JSONDecoder().decode(Tokens.self, from: data), t.token_type.lowercased() == "bearer",
                  !t.access_token.isEmpty, t.access_token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
                if refresh, let http = resp as? HTTPURLResponse {
                    if [400, 401].contains(http.statusCode),
                       (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String == "invalid_grant" {
                        throw IdentityError.expired
                    }
                    throw IdentityError.refresh
                }
                throw IdentityError.exchangeRequest
            }
            if t.refresh_token?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { t.refresh_token = nil }
            if http.url == req.url, let clientID = fields["client_id"] {
                t.identity = SessionData.exchangeIdentity(data, clientID: clientID)
            }
            return t
        }
    }
    deinit { session.finishTasksAndInvalidate() }
}

#if canImport(AuthenticationServices)
@MainActor
final class MercedesBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var browser: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private let window: NSWindow
    init(window: NSWindow) { self.window = window }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func open(_ request: MercedesAuthRequest) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let browser = ASWebAuthenticationSession(url: request.authorization, callbackURLScheme: MercedesAuthRequest.callback.scheme) { [weak self] url, error in
                    Task { @MainActor in
                        if let url { self?.finish(.success(url)) }
                        else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                            self?.finish(.failure(CancellationError()))
                        } else { self?.finish(.failure(IdentityError.browser)) }
                    }
                }
                self.browser = browser
                if #available(macOS 14.4, *) {
                    browser.additionalHeaderFields = request.browserRequest.allHTTPHeaderFields
                }
                browser.prefersEphemeralWebBrowserSession = true
                browser.presentationContextProvider = self
                if !browser.start() { finish(.failure(IdentityError.browser)) }
            }
        } onCancel: { Task { @MainActor in self.browser?.cancel(); self.finish(.failure(CancellationError())) } }
    }
    private func finish(_ result: Result<URL, Error>) {
        let pending = continuation
        continuation = nil
        browser = nil
        pending?.resume(with: result)
    }
}
#endif
