import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

@MainActor
final class ProfileTests: XCTestCase {
    private func environment() throws -> GarageStore {
        let suite = "com.merche.pruebas." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        return GarageStore(directory: directory, defaults: defaults) { cfg, log in
            MercedesService(cfg, session: MockProfile.session(), log: log)
        }
    }

    private func connection(_ user: String, subject: String? = nil) throws -> Connection {
        try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: "ES", sessionID: UUID(),
                       sessionData: { SessionData(expiresAt: nil, refreshable: true, permissions: nil, subject: subject, identity: [:]) },
                       access: { user })
    }

    func testQueryOnlyOpenAccountAndPreserveZeroAndFalse() async throws {
        let store = try environment()
        try await store.connect(connection("uno", subject: "persona-1"), account: "principal")
        try await store.connect(connection("dos"), account: "otra")
        let first = try XCTUnwrap(store.accounts.first)
        let otherValue = try XCTUnwrap(store.accounts.last)
        XCTAssertEqual(store.selectedAccount?.id, first.id)
        var a = AccountInfo(), b = AccountInfo()
        await store.fetchDetails(otherValue) { b.receive($0) }
        XCTAssertEqual(b.profile.name, "Marcos Ruiz")
        XCTAssertNil(b.profile.identity["sub"])
        XCTAssertTrue(b.failures.isEmpty)
        await store.fetchDetails(first) { a.receive($0) }
        XCTAssertEqual(a.profile.name, "Ana María López Pérez")
        XCTAssertEqual(a.profile.contact.first?.text, "ana@example.invalid")
        XCTAssertEqual(a.profile.identity["sub"]?.text, "persona-1")
        XCTAssertNil(a.profile.identity["access_token"])
        XCTAssertNil(a.profile.user["pin"])
        XCTAssertEqual(a.profile.communications.first?.text, "No")
        XCTAssertEqual(a.profile.address.first?.text, "Calle de prueba\nMadrid")
        XCTAssertTrue(a.profile.identification.contains { $0.title == "Estado del PIN" && $0.text == "Configurado" })
        XCTAssertFalse(a.profile.identification.contains { $0.text == "1234" })
        XCTAssertEqual(a.agreements.first?.title, "Condiciones")
        XCTAssertEqual(a.agreements.first?.text, "Aceptado · v2")
        XCTAssertNotNil(a.photo)
        XCTAssertEqual(first.log.calls.map(\.operation), [.garage])
        XCTAssertEqual(otherValue.log.calls.map(\.operation), [.garage])
        XCTAssertEqual(store.selectedAccount?.id, first.id)
        let permissions = AccountProfile.permissions(try XCTUnwrap(otherValue.vehicles.first))
        XCTAssertEqual(permissions.first { $0.title == "Titular" }?.text, "No")
        XCTAssertEqual(permissions.first { $0.title == "Nivel de confianza" }?.text, "0")
        XCTAssertEqual(AccountProfile.permissions(try XCTUnwrap(first.vehicles.first)).first { $0.title == "Titular" }?.text, "Sí")
    }

    func testAgreementsIncludePastDocumentsAndStatusesAcrossGroups() async throws {
        let log = RequestLog()
        let client = MercedesService(try connection("conjunto"), session: MockProfile.session(), log: log)
        defer { client.close() }
        guard case let .agreements(rows, partial) = try await client.fetchAccountSection(.agreements, subject: nil) else {
            return XCTFail("Missing agreements")
        }
        XCTAssertFalse(partial)
        XCTAssertEqual(rows.map(\.title), ["Condiciones", "Preferencias", "Privacidad", "Servicios digitales"])
        XCTAssertTrue(rows[0].text.hasPrefix("Aceptado · v2 · "))
        XCTAssertEqual(rows[1].text, "Rechazado")
        XCTAssertEqual(rows[2].text, "Sin revisar · v3")
        XCTAssertEqual(rows[3].text, "Aceptado")
        XCTAssertEqual(rows.map { $0.link?.absoluteString }, [
            "https://documentos.example.invalid/condiciones.pdf", nil,
            "https://documentos.example.invalid/privacidad?version=3#texto",
            "https://documentos.example.invalid/servicios"
        ])
        XCTAssertTrue(log.calls.isEmpty)
    }

    func testInvalidLinkDoesNotHideAgreementStatus() throws {
        let links: [String?] = [nil, "", "http://example.invalid", "file:///tmp/archivo", "javascript:void(0)",
                                "https:///sin-host", "/ruta", "//example.invalid", "https://usuario:clave@example.invalid",
                                "https://example.invalid:8000/doc", "https://example.invalid/\nprueba"]
        for link in links {
            let fields: AccountFields = ["NATCON": .map(["documents": .array([.map([
                "termsId": .string("Condiciones"), "acceptanceState": .string("REJECTED"),
                "href": link.map(JSONValue.string) ?? .null
            ])])])]
            let agreement = try XCTUnwrap(AccountProfile.agreements(fields).first)
            XCTAssertNil(agreement.link)
            XCTAssertEqual(agreement.text, "Rechazado")
        }
    }

    func testDocumentWithoutStatusKeepsLink() throws {
        let href = "https://documentos.example.invalid/terminos%20de%20uso.pdf"
        let fields: AccountFields = ["CUSTOM": .array([.map([
            "displayName": .string("Términos"), "href": .string(href)
        ])])]
        let agreement = try XCTUnwrap(AccountProfile.agreements(fields).first)
        XCTAssertEqual(agreement.link?.absoluteString, href)
        XCTAssertEqual(agreement.text, "Estado no disponible")
    }

    func testAgreementSearchExcludesURLs() {
        let agreement = AccountAgreement("Condiciones de navegación", "Aceptado · v7 · 2 dic 2026",
                                     href: "https://documentos.example.invalid/privado")
        for filter in ["", "NAVEGACION", "aceptado", "v7", "dic 2026"] {
            XCTAssertTrue(agreement.matches(with: filter))
        }
        XCTAssertFalse(agreement.matches(with: "privado"))
    }

    func testPartialAgreementsPreserveRowsWithoutExposingPrivateErrors() async throws {
        for token in ["parcial", "errores", "sinLDSSO", "sinRed"] {
            let client = MercedesService(try connection(token), session: MockProfile.session())
            defer { client.close() }
            let part = try await client.fetchAccountSection(.agreements, subject: nil)
            var info = AccountInfo()
            info.receive(try XCTUnwrap(part))
            XCTAssertEqual(info.agreements.map(\.title), token == "sinLDSSO" ? ["Condiciones", "Preferencias"] : ["Condiciones"])
            XCTAssertEqual(info.failures[.agreements], "Mercedes me ha devuelto información incompleta.")
            if token != "errores" { XCTAssertEqual(info.agreements.first?.link?.lastPathComponent, "condiciones.pdf") }
        }
    }

    func testOtherAppOmitsECEDocumentIdentifiers() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var app = AppIdentifiers()
        app.name = "otra-aplicacion"
        app.save(in: defaults)
        let config = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: "ES",
                                    sessionID: UUID(), preferences: defaults, access: { "sinLDSSO" })
        let client = MercedesService(config, session: MockProfile.session())
        defer { client.close() }
        guard case let .agreements(rows, partial) = try await client.fetchAccountSection(.agreements, subject: nil) else {
            return XCTFail("Did not query the available groups")
        }
        XCTAssertTrue(partial)
        XCTAssertEqual(rows.count, 2)
    }

    func testOtherHTTP400DoesNotRetryOrAffectProfile() async throws {
        let store = try environment()
        try await store.connect(connection("otro400"), account: "principal")
        let account = try XCTUnwrap(store.accounts.first)
        var info = AccountInfo()
        await store.fetchDetails(account) { info.receive($0) }
        XCTAssertTrue(info.agreements.isEmpty)
        XCTAssertEqual(info.failures[.agreements], "Mercedes me respondió con HTTP 400.")
        XCTAssertEqual(info.failures.count, 1)
        XCTAssertEqual(info.profile.name, "Marcos Ruiz")
        XCTAssertEqual(account.log.calls.map(\.operation), [.garage])
    }

    func testPhotoAcceptsBytesWithoutImageTypeAndRejectsInvalidContent() async throws {
        let client = MercedesService(try connection("uno"), session: MockProfile.session())
        defer { client.close() }
        guard case .photo(let image) = try await client.fetchAccountSection(.photo, subject: nil) else {
            return XCTFail("Missing profile photo")
        }
        #if canImport(ImageIO)
        XCTAssertEqual(image.width, 1)
        #else
        XCTAssertEqual(PixelBuffer(image)?.width, 1)
        #endif
        XCTAssertThrowsError(try AccountResource.photo.parse(Data("sin imagen".utf8), subject: nil))
    }

    func testSignedPhotoKeepsURLAndReceivesNoCredentials() async throws {
        let log = RequestLog()
        let client = MercedesService(try connection("foto302"), session: MockProfile.session(), log: log)
        defer { client.close() }
        guard case .photo(let image) = try await client.fetchAccountSection(.photo, subject: nil) else {
            return XCTFail("Missing photo after redirect")
        }
        #if canImport(ImageIO)
        XCTAssertEqual(image.width, 1)
        #else
        XCTAssertEqual(PixelBuffer(image)?.width, 1)
        #endif
        XCTAssertTrue(log.calls.isEmpty)
    }

    func testPhotoRejectsForeignOrInsecureDestinations() {
        let host = "ejemplo.blob.core.windows.net"
        let path = "/foto.jpeg?se=fecha&sig=firma"
        let rejections: [String?] = [
            nil, "/foto", "http://" + host + path, "https://usuario@" + host + path,
            "https://" + host + ":8080" + path, "https://" + host + ".invalid" + path,
            "https://otro.invalid" + path, "https://" + host + path + "#fragmento",
            "https://" + host + "/foto.jpeg?se=fecha&sig=", "https://" + host + "/foto.jpeg?sig=firma"
        ]
        for destination in rejections { XCTAssertThrowsError(try MercedesService.signedPhotoRequest(destination)) }
    }

    func testOnlyPhotoFollowsRedirectsAndDownloadNeverRefreshesAccess() async throws {
        for (account, resource, expectedValue) in [("foto302", AccountResource.profile, 302),
                                           ("doble302", .photo, 302), ("foto401", .photo, 401)] {
            let config = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: "ES",
                                        sessionID: UUID(), refreshAfterRejection: { _ in
                XCTFail("The photo store must never trigger a token refresh")
                throw IdentityError.refresh
            }, access: { account })
            let client = MercedesService(config, session: MockProfile.session())
            defer { client.close() }
            do {
                _ = try await client.fetchAccountSection(resource, subject: nil)
                XCTFail("Accepted an invalid redirect or response")
            } catch AppError.http(let status) {
                XCTAssertEqual(status, expectedValue)
            }
        }
    }

    func testPhotoHTTP400KeepsRemainingAccountDetailsVisible() async throws {
        let store = try environment()
        try await store.connect(connection("foto400"), account: "principal")
        var result = AccountInfo()
        let account = try XCTUnwrap(store.accounts.first)
        await store.fetchDetails(account) { result.receive($0) }
        XCTAssertNil(result.photo)
        XCTAssertEqual(result.failures[.photo], "Mercedes me respondió con HTTP 400.")
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(result.profile.name, "Marcos Ruiz")
        XCTAssertEqual(result.agreements.count, 1)
        XCTAssertEqual(account.log.calls.map(\.operation), [.garage])
        XCTAssertNil(store.warning)
    }

    func testPartialDenialAndRejectionOfAnotherIdentity() async throws {
        let store = try environment()
        try await store.connect(connection("denegado", subject: "diferente"), account: "cuenta")
        var result = AccountInfo()
        await store.fetchDetails(try XCTUnwrap(store.accounts.first)) { result.receive($0) }
        XCTAssertNotNil(result.failures[.openID])
        XCTAssertNotNil(result.failures[.profile])
        XCTAssertNil(result.failures[.photo])
        XCTAssertEqual(result.profile.identity["sub"]?.text, "diferente")
        XCTAssertTrue(result.profile.contact.isEmpty)
        XCTAssertTrue(result.profile.user.isEmpty)
        XCTAssertEqual(result.agreements.count, 1)
        XCTAssertEqual(store.vehicle?.id, "COMPARTIDO")
        XCTAssertNil(store.accounts.first?.failure)
        XCTAssertNil(store.warning)
    }

    func testPreviousSessionRefreshCompletesProfile() async throws {
        actor Access {
            var refreshes = 0
            func data() -> SessionData {
                SessionData(expiresAt: nil, refreshable: true, permissions: nil,
                            subject: refreshes == 0 ? nil : "persona-1", identity: [:])
            }
            func token() -> String { refreshes == 0 ? "anterior" : "uno" }
            func renew() -> String { refreshes += 1; return token() }
        }
        let access = Access()
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: "ES", sessionID: UUID(),
                                 sessionData: { await access.data() },
                                 refreshAfterRejection: { _ in await access.renew() }, access: { await access.token() })
        let store = try environment()
        try await store.connect(cfg)
        var result = AccountInfo()
        await store.fetchDetails(try XCTUnwrap(store.accounts.first)) { result.receive($0) }
        let refreshes = await access.refreshes
        XCTAssertEqual(refreshes, 1)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(result.profile.name, "Ana María López Pérez")
        XCTAssertEqual(result.profile.identity["email"], .string("alternativo@example.invalid"))
        XCTAssertEqual(result.session?.subject, "persona-1")
    }

    func testDiscardProfileCompletedAfterSignOut() async throws {
        let store = try environment()
        var paused: CheckedContinuation<SessionData, Never>?
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: "ES", sessionID: UUID(),
                                 sessionData: { await withCheckedContinuation { paused = $0 } }, access: { "uno" })
        try await store.connect(cfg, account: "cuenta")
        let account = try XCTUnwrap(store.accounts.first)
        let task = Task { await store.fetchDetails(account) { _ in XCTFail("Reused a profile from a previous session") } }
        let limit = ContinuousClock.now + .seconds(2)
        while paused == nil && ContinuousClock.now < limit { await Task.yield() }
        store.removeAccount("cuenta")
        try await store.connect(connection("dos"), account: "cuenta")
        let saved = try XCTUnwrap(paused)
        saved.resume(returning: SessionData(expiresAt: nil, refreshable: false, permissions: nil, subject: "anterior", identity: [:]))
        await task.value
        XCTAssertEqual(store.accounts.count, 1)
    }

    func testIdentityOnlyFromTokenExchangeAndKeychainCompatibility() throws {
        let now = Date(timeIntervalSince1970: 10000)
        func tokenExchange(_ changes: AccountFields = [:], algorithm: String = "RS256") throws -> AccountFields {
            func part(_ object: AccountFields) throws -> String {
                try JSONEncoder().encode(object).base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            }
            var payload: AccountFields = ["iss": .string("https://id.mercedes-benz.com"), "aud": .string("app"),
                                        "sub": .string("sujeto"), "exp": .int(11000), "iat": .int(9999),
                                        "email": .string("prueba@example.invalid"), "nonce": .string("excluido")]
            payload.merge(changes) { _, newValue in newValue }
            let jwt = try part(["alg": .string(algorithm)]) + "." + part(payload) + ".YWJj"
            let data = try JSONEncoder().encode(["id_token": jwt])
            return SessionData.exchangeIdentity(data, clientID: "app", now: now)
        }
        let fields = try tokenExchange()
        XCTAssertEqual(fields["sub"], .string("sujeto"))
        XCTAssertNil(fields["nonce"])
        XCTAssertTrue(try tokenExchange(algorithm: "none").isEmpty)
        for (key, value) in ["iss": JSONValue.string("https://otro.invalid"), "aud": .array([.string("app"), .string("otro")]),
                             "azp": .string("otra"), "exp": .int(9000), "iat": .int(10200), "sub": .null] {
            XCTAssertTrue(try tokenExchange([key: value]).isEmpty)
        }
        let previous = Data(#"{"cliente":"app","idSesion":"00000000-0000-0000-0000-000000000001","tokens":{"access_token":"sintetico","token_type":"Bearer"}}"#.utf8)
        var session = try JSONDecoder().decode(SavedSession.self, from: previous)
        XCTAssertNil(session.subject)
        session.renew(with: .init(access_token: "nuevo", token_type: "Bearer", expires_in: 300, refresh_token: nil,
                                  scope: "openid", identity: fields))
        let encoded = try JSONEncoder().encode(session)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("prueba@example.invalid"))
        let restored = try JSONDecoder().decode(SavedSession.self, from: encoded)
        XCTAssertEqual(restored.subject, "sujeto")
        XCTAssertTrue(restored.tokens.identity.isEmpty)
    }

    func testDetailsHistoryCombinesVINAndFINAndSeparatesBranches() async throws {
        let store = try environment()
        let firstValue = Date(timeIntervalSince1970: 1796987100)
        func save(_ car: String, _ branch: String, _ unitSymbol: String, _ seconds: Double) {
            let entry = HistoryEntry(vehicle: car, name: "Ejemplo", branch: branch, key: "odo", unitSymbol: unitSymbol,
                                          value: .int(0), number: 0, segment: UUID())
            store.telemetryHistory.save([entry], at: firstValue.addingTimeInterval(seconds)) { _ in XCTFail("Save failed") }
        }
        save("FIN", "Tipada", "km", 0)
        save("VIN", "Tipada", "mi", 1)
        save("VIN", "VEP", "km", 2)
        save("AJENO", "VEP", "km", 3)
        let rows = try await store.telemetryHistory.summary(for: ["VIN": ["VIN", "FIN"], "NUEVO": ["NUEVO"]])
        XCTAssertEqual(rows.count, 1)
        let result = try XCTUnwrap(rows["VIN"])
        XCTAssertEqual(result.signals, 2)
        XCTAssertEqual(result.readings, 3)
        XCTAssertEqual(result.first, firstValue)
        XCTAssertEqual(result.last, firstValue.addingTimeInterval(2))
    }
}

final class MockProfile: URLProtocol {
    static func session() -> URLSession {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockProfile.self]
        return URLSession(configuration: options)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private static let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
    private static let destination = "https://ejemplo.blob.core.windows.net/profilepicture/"
    private static let signature = ".jpeg?se=2026-12-13T10%3A00%3A00Z&sig=a%2Bb%2Fc%3D"

    private func respondWithRedirect(_ url: URL, account: String) {
        let location = Self.destination + account + Self.signature
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": location])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func startLoading() {
        let url = request.url!
        let token = request.value(forHTTPHeaderField: "Authorization")
        let group = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "subsystem" }?.value
        if url.path != "/v2/user/agreements" || group != nil {
            XCTAssertNil(request.value(forHTTPHeaderField: "ldsso-appId"))
            XCTAssertNil(request.value(forHTTPHeaderField: "ldsso-appVersion"))
        }
        if url.host == "ejemplo.blob.core.windows.net" {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertFalse(request.httpShouldHandleCookies)
            for name in ["Authorization", "X-SessionId", "X-TrackingId", "X-ApplicationName", "Cookie", "Referer"] {
                XCTAssertNil(request.value(forHTTPHeaderField: name))
            }
            if url.path == "/profilepicture/doble302.jpeg" {
                respondWithRedirect(url, account: "foto302")
                return
            }
            let denied = url.path == "/profilepicture/foto401.jpeg"
            XCTAssertEqual(url.absoluteString, Self.destination + (denied ? "foto401" : "foto302") + Self.signature)
            let response = HTTPURLResponse(url: url, statusCode: denied ? 401 : 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !denied { client?.urlProtocol(self, didLoad: Self.pixel) }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let token, ["Bearer foto302", "Bearer doble302", "Bearer foto401"].contains(token) {
            XCTAssertEqual(url.host, "garaje.invalid")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-SessionId"))
            respondWithRedirect(url, account: String(token.dropFirst(7)))
            return
        }
        let first = token == "Bearer uno"
        XCTAssertTrue(["Bearer uno", "Bearer dos", "Bearer denegado", "Bearer anterior", "Bearer foto400",
                       "Bearer conjunto", "Bearer parcial", "Bearer errores", "Bearer sinLDSSO", "Bearer sinRed", "Bearer otro400"].contains(token))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-SessionId"))
        XCTAssertEqual(url.host, url.path == "/idp/userinfo.openid" ? "id.mercedes-benz.com" : "garaje.invalid")
        var status = 200
        var text = "{}"
        var image: Data?
        switch url.path {
        case "/v2/vehicles":
            text = #"{"assignedVehicles":[{"vin":"COMPARTIDO","fin":"FIN","carline":"254","licensePlate":"1234 ABC","isOwner":\#(first),"authorizationType":"USER","trustLevel":0,"isTemporarilyAccessible":false,"canReceiveVAC":true,"salesRelatedInformation":{"baumuster":{"baumusterDescription":"GLC 300 e 4MATIC"}}}]}"#
        case "/v1/user":
            if token == "Bearer anterior" { status = 401; break }
            if token == "Bearer denegado" { status = 403; break }
            text = first
                ? #"{"firstName":"Ana María","lastName1":"López","lastName2":"Pérez","accountCountryCode":"ES","preferredLanguageCode":"es-ES","email":"ana@example.invalid","mobilePhoneNumber":"+34 600 000 000","isEmailVerified":true,"isMobileVerified":false,"birthday":"1990-02-01","addressLines":["Calle de prueba","Madrid"],"communicationPreference":{"contactedByEmail":false},"userPinStatus":"SET","pin":"1234","ciamId":"id-sintetico"}"#
                : #"{"firstName":"Marcos","lastName1":"Ruiz"}"#
        case "/idp/userinfo.openid":
            XCTAssertNotEqual(token, "Bearer dos")
            text = #"{"sub":"persona-1","email":"alternativo@example.invalid","access_token":"excluido"}"#
        case "/v1/user/profilepicture":
            XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Accept"))
            if token == "Bearer foto400" {
                status = 400
                text = #"{"message":"dato privado del servicio"}"#
                break
            }
            if first {
                image = Self.pixel
            } else { status = 404 }
        case "/v2/user/agreements":
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertNil(request.httpBody)
            let conditions = #"{"CODO":[{"displayName":"Condiciones","version":"2","acceptanceState":"ACCEPTED","href":"https://documentos.example.invalid/condiciones.pdf"}]}"#
            let preferences = #"{"CUSTOM":[{"displayName":"Preferencias","acceptanceState":"REJECTED"}]}"#
            if let group {
                XCTAssertTrue(["Bearer sinLDSSO", "Bearer sinRed"].contains(token))
                if token == "Bearer sinRed", group != "CODO" {
                    XCTAssertEqual(group, "CUSTOM")
                    client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                    return
                }
                XCTAssertEqual(url.query, (group == "CODO" ? "returnOnlyNewCodoDocuments=false&" : "") + "subsystem=" + group)
                switch group {
                case "CODO": text = conditions
                case "CUSTOM": text = preferences
                case "TOAS", "NATCON", "ONEDOC": text = "{}"
                default: XCTFail("Unexpected group")
                }
                break
            }
            XCTAssertEqual(url.query, "returnOnlyNewCodoDocuments=false")
            let usesDefaultClient = request.value(forHTTPHeaderField: "X-ApplicationName") == AppIdentifiers.eceName
            XCTAssertEqual(request.value(forHTTPHeaderField: "ldsso-appId"), usesDefaultClient ? "2004" : nil)
            XCTAssertEqual(request.value(forHTTPHeaderField: "ldsso-appVersion"), usesDefaultClient ? "2004_128" : nil)
            switch token {
            case "Bearer conjunto":
                text = #"""
                {"CODO":[{"displayName":"Condiciones","version":"2","acceptanceState":"ACCEPTED","timeOfAcceptance":1766505600,"href":"https://documentos.example.invalid/condiciones.pdf"}],
                 "CUSTOM":[{"displayName":"Preferencias","acceptanceState":"REJECTED"}],
                 "LDSSO":[{"displayName":"Privacidad","acceptanceState":"UNSEEN_VIA_RISINGSTARS","version":"3","href":"https://documentos.example.invalid/privacidad?version=3#texto"}],
                 "TOAS":{"checkboxes":[{"texts":[{"displayName":"Servicios digitales","acceptanceState":"ACCEPTED","href":"https://documentos.example.invalid/servicios"}]}]},
                 "errors":[]}
                """#
            case "Bearer parcial":
                status = 206
                text = conditions
            case "Bearer errores":
                text = #"{"CODO":[{"displayName":"Condiciones","acceptanceState":"ACCEPTED"}],"errors":[{"subsystem":"LDSSO","error":"dato privado"}]}"#
            case "Bearer sinLDSSO", "Bearer sinRed":
                status = 400
                text = #"{"message":"Missing ldsso headers"}"#
            case "Bearer otro400":
                status = 400
                text = #"{"message":"dato privado"}"#
            default: text = conditions
            }
        default: XCTFail("Unexpected request")
        }
        let kind = image == nil ? "application/json" : "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": kind])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: image ?? Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
