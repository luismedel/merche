#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

final class IdentityTests: XCTestCase {
    func testAccessWarningDistinguishesGarageFromSignIn() {
        XCTAssertEqual(MercedesSignIn.Step.garage.warning(AppError.http(418)), "No se pudo cargar el garaje (HTTP 418).")
        for code in [401, 403] {
            XCTAssertEqual(MercedesSignIn.Step.garage.warning(AppError.http(code)),
                           "Mercedes-Benz denegó el acceso al garaje (HTTP \(code)).")
        }
        let error = URLError(.timedOut)
        XCTAssertNotEqual(MercedesSignIn.Step.access.warning(error), MercedesSignIn.Step.garage.warning(error))
    }

    func testCodeRequiresMatchingCallbackAndState() throws {
        let s = try MercedesAuthRequest(clientID: "cliente-local", permissions: "openid  lectura")
        let parameters = try XCTUnwrap(URLComponents(url: s.authorization, resolvingAgainstBaseURL: false)?.queryItems)
        let challenge = Data(SHA256.hash(data: Data(s.verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertTrue(parameters.contains(.init(name: "code_challenge", value: challenge)))
        XCTAssertTrue(parameters.contains(.init(name: "code_challenge_method", value: "S256")))
        XCTAssertTrue(parameters.contains(.init(name: "scope", value: "openid lectura")))
        XCTAssertEqual(s.verifier.count, 43)
        let next = try MercedesAuthRequest(clientID: s.clientID, permissions: "")
        XCTAssertNotEqual(s.status, next.status)
        XCTAssertNotEqual(s.sessionID, next.sessionID)
        if #available(macOS 14.4, *) {
            XCTAssertEqual(s.browserRequest.value(forHTTPHeaderField: "X-SessionId"), s.sessionID.uuidString)
        }
        let callback = "rismycar://login-callback"
        XCTAssertEqual(MercedesAuthRequest.callback.scheme, "rismycar")
        XCTAssertTrue(parameters.contains(.init(name: "redirect_uri", value: callback)))
        XCTAssertEqual(try s.code(from: URL(string: callback + "?state=\(s.status)&code=ok")!), "ok")
        for r in [callback + "?code=ok", callback + "?state=malo&code=ok", callback + "?state=\(s.status)&code=a&code=b",
                  callback + "?state=\(s.status)&error=access_denied", callback + "/otro?state=\(s.status)&code=ok",
                  callback + "?state=\(s.status)&code=ok#fragmento", "rismycar://otro?state=\(s.status)&code=ok",
                  "com.merche:/oauth/callback?state=\(s.status)&code=ok"] {
            XCTAssertThrowsError(try s.code(from: URL(string: r)!))
        }
    }

    func testDottedCallbackRetriesWithoutProfileAndReceivesCode() async throws {
        var attempts: [MercedesAuthRequest] = []
        let (accepted, code) = try await MercedesAuthRequest.authorize { request in
            attempts.append(request)
            let response = attempts.count == 1
                ? "error_description=Invalid%20scope&state=\(request.status)&error=invalid_scope#."
                : "code=a%2Bb%26c&state=\(request.status)#."
            return try request.code(from: XCTUnwrap(URL(string: "rismycar://login-callback?" + response)))
        }
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(accepted.permissions, "openid offline_access")
        XCTAssertNotEqual(attempts.first?.status, accepted.status)
        XCTAssertNotEqual(attempts.first?.verifier, accepted.verifier)
        XCTAssertEqual(code, "a+b&c")
    }

    func testDottedCallbackRequiresUnambiguousURLStateAndResponse() throws {
        let s = try MercedesAuthRequest()
        let callback = "rismycar://login-callback"
        let query = "?state=\(s.status)&error=invalid_scope"
        for r in ["rismycar://otro" + query + "#.", callback + "/otro" + query + "#.",
                  callback + "?error=invalid_scope#.", callback + "?state=otro&error=invalid_scope#.",
                  callback + query + "&state=\(s.status)#.", callback + query + "&code=ok#.",
                  callback + query + "&error=invalid_scope#.", callback + query + "#", callback + query + "#%2E",
                  callback + query + "#..", callback + query + "#.code=ok",
                  callback + "?state=\(s.status)#code=ok", callback + "?code=ok#state=\(s.status)"] {
            let url = try XCTUnwrap(URL(string: r))
            XCTAssertThrowsError(try s.code(from: url)) { error in
                XCTAssertEqual(error as? IdentityError, .callback)
            }
        }
    }

    func testRequestRefreshAndFallBackToBasicAccessOnlyForInvalidScope() async throws {
        var serviceRequests: [MercedesAuthRequest] = []
        let (basic, code) = try await MercedesAuthRequest.authorize { request in
            serviceRequests.append(request)
            let result = serviceRequests.count <= 2 ? URLQueryItem(name: "error", value: "invalid_scope") : .init(name: "code", value: "ok")
            return try request.code(from: MercedesAuthRequest.callback.appending(queryItems: [
                .init(name: "state", value: request.status), result
            ]))
        }
        XCTAssertEqual(code, "ok")
        XCTAssertEqual(serviceRequests.count, 3)
        let profile = try XCTUnwrap(serviceRequests.first)
        let initial = try XCTUnwrap(serviceRequests.dropFirst().first)
        func parameter(_ name: String, for request: MercedesAuthRequest) -> String? {
            URLComponents(url: request.authorization, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
        }
        XCTAssertEqual(parameter("scope", for: profile), "openid offline_access profile email phone address")
        XCTAssertEqual(parameter("prompt", for: profile), "consent")
        XCTAssertNotEqual(profile.status, initial.status)
        XCTAssertNotEqual(profile.verifier, initial.verifier)
        XCTAssertEqual(parameter("scope", for: initial), "openid offline_access")
        XCTAssertEqual(parameter("prompt", for: initial), "consent")
        XCTAssertEqual(parameter("scope", for: basic), "openid")
        XCTAssertNil(parameter("prompt", for: basic))
        XCTAssertNotEqual(initial.status, basic.status)
        XCTAssertNotEqual(initial.verifier, basic.verifier)

        for error in ["access_denied", "invalid_scope"] {
            var attempts = 0
            do {
                _ = try await MercedesAuthRequest.authorize { request in
                    attempts += 1
                    return try request.code(from: MercedesAuthRequest.callback.appending(queryItems: [
                        .init(name: "state", value: error == "access_denied" ? request.status : "incorrecto"),
                        .init(name: "error", value: error)
                    ]))
                }
                XCTFail("Expected an authorization failure")
            } catch let failure as IdentityError {
                XCTAssertEqual(failure, error == "access_denied" ? .rejected : .callback)
            }
            XCTAssertEqual(attempts, 1)
        }
    }

    @MainActor
    func testKeychainRestoresRefreshesAndSignsOut() async throws {
        let name = "com.merche.pruebas." + UUID().uuidString
        let keychain = MercedesKeychain(service: name)
        defer { try? keychain.delete() }
        XCTAssertNil(try keychain.read())
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockMercedes.self]
        let request = try MercedesAuthRequest()
        let log = RequestLog()
        _ = try await request.exchange("a+b&c", session: URLSession(configuration: options),
                                       log: log, keychain: keychain)
        let onOpen = MercedesKeychain(service: name)
        let saved = try XCTUnwrap(onOpen.read())
        XCTAssertEqual(saved.sessionID, request.sessionID)
        XCTAssertLessThan(try XCTUnwrap(saved.expiresAt).timeIntervalSinceNow, 2)
        let recovered = MercedesCredential(saved, session: URLSession(configuration: options),
                                           log: log, keychain: onOpen)
        let access = try await recovered.access()
        XCTAssertEqual(access, "actualizado")
        let refreshed = try XCTUnwrap(onOpen.read())
        XCTAssertEqual(refreshed.tokens.refresh_token, "renueva")
        XCTAssertGreaterThan(try XCTUnwrap(refreshed.expiresAt).timeIntervalSinceNow, 3500)
        let next = MercedesCredential(refreshed, session: URLSession(configuration: options),
                                      log: log, keychain: onOpen)
        let reused = try await next.access()
        XCTAssertEqual(reused, access)
        XCTAssertEqual(log.calls.map(\.operation), [.tokenExchange, .refresh])
        XCTAssertEqual(log.calls.map(\.status), ["Acceso con renovación", "Sesión renovada"])

        let replacement = SavedSession(clientID: saved.clientID, sessionID: UUID(),
                                      tokens: refreshed.tokens, expiresAt: refreshed.expiresAt)
        try onOpen.save(replacement)
        XCTAssertThrowsError(try keychain.update(saved))
        XCTAssertEqual(try keychain.read()?.sessionID, replacement.sessionID)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = GarageStore(defaults: defaults)
        MercedesSignIn(keychain: onOpen).signOut(in: store)
        XCTAssertNil(store.warning)
        XCTAssertNil(try keychain.read())
        XCTAssertThrowsError(try keychain.update(refreshed))
        XCTAssertNil(try keychain.read())
    }

    @MainActor
    func testSavedSessionRetriesAtStartupWithoutSignIn() async throws {
        let name = "com.merche.pruebas." + UUID().uuidString
        let keychain = MercedesKeychain(service: name)
        defer { try? keychain.delete() }
        let saved = SavedSession(clientID: "cliente", sessionID: UUID(),
                                     tokens: .init(access_token: "actualizado", token_type: "Bearer",
                                                   expires_in: 3600, refresh_token: nil),
                                     expiresAt: Date().addingTimeInterval(3600))
        try keychain.save(saved)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockMercedes.self]
        var offlineMode = true
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        defer { SnapshotStore.waitForWrites(); try? FileManager.default.removeItem(at: directory) }
        let store = GarageStore(directory: directory, defaults: defaults) { cfg, log in
            if offlineMode { throw URLError(.notConnectedToInternet) }
            let local = try Connection(base: "https://garaje.invalid", consumption: "", events: nil,
                                       country: "ES", sessionID: cfg.sessionID, access: cfg.access)
            return MercedesService(local, session: URLSession(configuration: options), log: log)
        }
        let signIn = MercedesSignIn(keychain: keychain)
        await signIn.restore(in: store)?.value
        XCTAssertEqual(store.source, .empty)
        XCTAssertNotNil(store.warning)
        XCTAssertTrue(signIn.canRestore)
        XCTAssertEqual(try keychain.read()?.sessionID, saved.sessionID)
        offlineMode = false
        store.warning = nil
        await signIn.restore(in: store)?.value
        XCTAssertNil(store.warning)
        XCTAssertEqual(store.source, .service)
        XCTAssertEqual(store.vehicle?.id, "PROPIO")
        XCTAssertEqual(store.log.calls.map(\.operation), [.garage])
        XCTAssertEqual(store.log.calls.first?.request.value(forHTTPHeaderField: "X-SessionId"),
                       saved.sessionID.uuidString)
        signIn.signOut(in: store)
        XCTAssertNil(signIn.restore(in: store))
        XCTAssertEqual(store.source, .empty)

        var expired = saved
        expired.expiresAt = .distantPast
        try keychain.save(expired)
        await signIn.restore(in: store)?.value
        XCTAssertFalse(signIn.canRestore)
        XCTAssertNil(try keychain.read())
        XCTAssertEqual(store.warning, IdentityError.expired.localizedDescription)
    }

    func testTokenExchangeRefreshAndGarageAccess() async throws {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockMercedes.self]
        let session = URLSession(configuration: options)
        let request = try MercedesAuthRequest()
        let parameters = try XCTUnwrap(URLComponents(url: request.authorization, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(parameters.filter { $0.name == "client_id" }.map(\.value), [request.clientID])
        let callback = URL(string: "rismycar://login-callback")!.appending(queryItems: [
            .init(name: "state", value: request.status), .init(name: "code", value: "a+b&c")
        ])
        let log = RequestLog()
        let credential = try await request.exchange(request.code(from: callback), session: session, log: log)
        let cfg = try Connection(base: ECERegion.bff, consumption: "", events: nil, country: "ES", sessionID: request.sessionID) {
            try await credential.access()
        }
        let service = MercedesService(cfg, session: session, log: log)
        let listedAt = try await service.garage()
        XCTAssertEqual(listedAt.vehicles.first?.id, "PROPIO")
        let calls = await log.calls
        XCTAssertEqual(calls.map(\.operation), [.tokenExchange, .refresh, .garage])
        XCTAssertEqual(calls.map(\.httpCode), [200, 200, 200])
        for call in calls {
            XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-SessionId"), request.sessionID.uuidString)
        }
        XCTAssertTrue(calls[0].curl.contains("code=a%2Bb%26c"))
        XCTAssertTrue(calls[0].curl.contains("code_verifier=" + request.verifier))
        XCTAssertTrue(calls[1].curl.contains("refresh_token=renueva"))
        XCTAssertTrue(calls[2].curl.contains("Bearer actualizado"))
    }

    @MainActor
    func testEarlyRejectionRefreshesOnceAndSavesRotatedToken() async throws {
        let keychain = MercedesKeychain(service: "com.merche.pruebas." + UUID().uuidString)
        defer { try? keychain.delete() }
        let request = try MercedesAuthRequest()
        let saved = SavedSession(clientID: request.clientID, sessionID: request.sessionID,
                                 tokens: .init(access_token: "rechazado", token_type: "Bearer",
                                               expires_in: 3600, refresh_token: "rotar"), expiresAt: .distantFuture)
        try keychain.save(saved)
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockMercedes.self]
        let log = RequestLog()
        let credential = MercedesCredential(saved, session: URLSession(configuration: options), log: log, keychain: keychain)
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: "ES", sessionID: request.sessionID,
                                 refreshAfterRejection: { try await credential.access(afterRejection: $0) }) { try await credential.access() }
        let service = MercedesService(cfg, session: URLSession(configuration: options), log: log)
        defer { service.close() }
        let garage = try await service.garage()
        XCTAssertEqual(garage.vehicles.first?.id, "PROPIO")
        let late = try await credential.access(afterRejection: "rechazado")
        XCTAssertEqual(late, "actualizado")
        XCTAssertEqual(log.calls.map(\.httpCode), [401, 200, 200])
        XCTAssertEqual(log.calls.map(\.operation), [.garage, .refresh, .garage])
        XCTAssertEqual(try keychain.read()?.tokens.refresh_token, "rotado")

        do {
            _ = try await service.consumption("DEMO")
            XCTFail("Expected a second rejection from the resource")
        } catch AppError.http(401) {}
        XCTAssertEqual(log.calls.suffix(3).map(\.httpCode), [401, 200, 401])
    }
}

private final class MockMercedes: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), AppIdentifiers().defaultUserAgent)
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-SessionId").flatMap(UUID.init(uuidString:)))
        let url = request.url!
        let json: String
        var status = 200
        if url.host == "id.mercedes-benz.com" {
            XCTAssertEqual(url.path, "/as/token.oauth2")
            XCTAssertEqual(request.httpMethod, "POST")
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 512)
                var n = stream.read(&buffer, maxLength: buffer.count)
                while n > 0 { body.append(contentsOf: buffer.prefix(n)); n = stream.read(&buffer, maxLength: buffer.count) }
            }
            let form = String(decoding: body, as: UTF8.self)
            XCTAssertTrue(form.contains("client_id=62778dc4-1de3-44f4-af95-115f06a3a008"))
            if form.contains("grant_type=refresh_token") {
                if form.contains("refresh_token=renueva") {
                    json = #"{"access_token":"actualizado","token_type":"Bearer","expires_in":3600}"#
                } else {
                    XCTAssertTrue(form.contains("refresh_token=rotar") || form.contains("refresh_token=rotado"))
                    json = #"{"access_token":"actualizado","token_type":"Bearer","expires_in":3600,"refresh_token":"rotado"}"#
                }
            } else {
                XCTAssertTrue(form.contains("code=a%2Bb%26c"))
                XCTAssertTrue(form.contains("code_verifier="))
                XCTAssertTrue(form.split(separator: "&").contains("redirect_uri=rismycar%3A%2F%2Flogin-callback"))
                json = #"{"access_token":"inicial","token_type":"Bearer","expires_in":1,"refresh_token":"renueva"}"#
            }
        } else if request.value(forHTTPHeaderField: "Authorization") == "Bearer rechazado" || url.lastPathComponent == "consumption" {
            status = 401
            json = "{}"
        } else {
            XCTAssertEqual(url.path, "/v2/vehicles")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer actualizado")
            json = #"{"assignedVehicles":[{"vin":"PROPIO"}]}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
