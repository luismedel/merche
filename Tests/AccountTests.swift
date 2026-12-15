#if canImport(SwiftUI)
import SwiftUI
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

@MainActor
final class AccountTests: XCTestCase {
    private func environment() throws -> (GarageStore, MercedesKeychain) {
        let suite = "com.merche.pruebas." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let keychain = MercedesKeychain(service: suite)
        addTeardownBlock {
            for id in try keychain.accounts() { try keychain.forAccount(id).delete() }
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = GarageStore(directory: directory, defaults: defaults) { cfg, log in
            let local = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: cfg.country,
                                       sessionID: cfg.sessionID, preferences: cfg.preferences, access: cfg.access)
            return MercedesService(local, session: AccountTransport.session(), log: log)
        }
        return (store, keychain)
    }

    private func credential(_ token: String) -> SavedSession {
        SavedSession(clientID: "cliente", sessionID: UUID(),
                     tokens: .init(access_token: token, token_type: "Bearer", expires_in: 3600, refresh_token: nil),
                     expiresAt: .distantFuture)
    }

    private func connect(_ token: String, in store: GarageStore) async throws {
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, token: token, country: "ES")
        try await store.connect(cfg, account: token)
    }

    func testRestorePreviousAndNewAccountsAndSignOutOfOnlyOne() async throws {
        let (store, keychain) = try environment()
        let previous = credential("uno")
        var otherValue = credential("dos")
        try keychain.save(previous)
        try keychain.forAccount("segunda").save(otherValue)
        let signIn = MercedesSignIn(keychain: keychain)
        await signIn.restore(in: store)?.value
        XCTAssertEqual(store.accounts.count, 2)
        XCTAssertEqual(Set(store.garage.vehicles.map(\.id)), ["A", "B", "COMUN"])
        XCTAssertTrue(store.accounts.allSatisfy(\.isConnected))
        XCTAssertEqual(store.accounts(for: "COMUN").count, 2)
        store.renameAccount("segunda", name: " Trabajo ")
        store.selected = "B"
        let revision = store.session
        await store.loadConsumption("B")
        await store.controls.load("B")
        await store.loadImage(.topView, for: "B")
        XCTAssertEqual(store.data.consumptionByVehicle["B"]?.electric?.individual?.avg, 22)
        XCTAssertEqual(store.log.calls.map(\.operation), [.garage, .consumption, .controls, .topView])
        for call in store.log.calls {
            XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-SessionId"), otherValue.sessionID.uuidString)
            XCTAssertEqual(call.request.value(forHTTPHeaderField: "Authorization"), "Bearer dos")
        }
        XCTAssertEqual(store.account(for: "A")?.log.calls.count, 1)
        otherValue.renew(with: .init(access_token: "dos", token_type: "Bearer", expires_in: 600, refresh_token: "rotado"))
        try keychain.forAccount("segunda").update(otherValue)
        XCTAssertNil(try keychain.read()?.tokens.refresh_token)
        signIn.signOut(in: store, account: keychain.account)
        XCTAssertEqual(store.session, revision)
        XCTAssertEqual(store.selected, "B")
        XCTAssertEqual(store.garage.vehicles.map(\.id), ["B", "COMUN"])
        XCTAssertEqual(store.account(for: "COMUN")?.id, "segunda")
        XCTAssertThrowsError(try keychain.update(previous))
        XCTAssertEqual(try keychain.accounts(), ["segunda"])
        XCTAssertEqual(try keychain.forAccount("segunda").read()?.tokens.refresh_token, "rotado")
        store.signOut()
        await signIn.restore(in: store)?.value
        XCTAssertEqual(store.selectedAccount?.name, "Trabajo")
        signIn.signOut(in: store, account: "segunda")
        XCTAssertEqual(store.source, .empty)
        XCTAssertTrue(try keychain.accounts().isEmpty)
        XCTAssertTrue(store.log.calls.isEmpty)
    }

    func testSharedVehicleSwitchesControlsConsumptionAndTelemetryWithoutMixingBranches() async throws {
        let (store, _) = try environment()
        try await connect("uno", in: store)
        try await connect("dos", in: store)
        store.selected = "COMUN"
        let firstValue = store.controls
        func event(_ account: String, _ id: String, _ n: Int64, _ value: Int64) {
            store.receive(.init(branch: .typed, sequence: n, changes: [
                .init(identifier: id, full: false, readings: ["soc": .int(value)])
            ]), account: account)
        }
        event("uno", "F", 1, 41)
        event("dos", "COMUN", 1, 82)
        event("dos", "A", 2, 10)
        event("uno", "COMUN", 1, 0)
        XCTAssertEqual(store.data.statusByVehicle["COMUN"]?["soc"], .int(41))
        XCTAssertNil(store.data.statusByVehicle["A"])
        await store.loadConsumption("COMUN")
        XCTAssertEqual(store.data.consumptionByVehicle["COMUN"]?.electric?.individual?.avg, 11)
        store.selectAccount("dos", for: "COMUN")
        XCTAssertEqual(store.selected, "COMUN")
        XCTAssertFalse(firstValue === store.controls)
        XCTAssertNil(firstValue.vehicle)
        XCTAssertEqual(store.controls.vehicle, "COMUN")
        XCTAssertNil(store.data.consumptionByVehicle["COMUN"])
        XCTAssertEqual(store.data.statusByVehicle["COMUN"]?["soc"], .int(82))
        event("uno", "A", 3, 10)
        XCTAssertEqual(store.channelStatus, "Telemetría recibida")
        await store.loadConsumption("COMUN")
        XCTAssertEqual(store.data.consumptionByVehicle["COMUN"]?.electric?.individual?.avg, 22)
        store.removeAccount("dos")
        XCTAssertTrue(firstValue === store.controls)
        XCTAssertEqual(store.selectedAccount?.id, "uno")
        XCTAssertEqual(store.data.statusByVehicle["COMUN"]?["soc"], .int(41))
        XCTAssertEqual(store.data.consumptionByVehicle["COMUN"]?.electric?.individual?.avg, 11)
        XCTAssertTrue(store.channelStatus?.contains("incompleta") == true)
        XCTAssertTrue(store.telemetryStatus?.contains("incompleta") == true)
        store.telemetryHistory.waitForWrites()
    }

    func testOneFailureDoesNotPreventRestoringOtherAccounts() async throws {
        let (store, keychain) = try environment()
        try keychain.save(credential("uno"))
        try keychain.forAccount("segunda").save(credential("sinred"))
        let signIn = MercedesSignIn(keychain: keychain)
        await signIn.restore(in: store)?.value
        XCTAssertEqual(store.source, .service)
        XCTAssertEqual(store.garage.vehicles.map(\.id), ["A", "COMUN"])
        XCTAssertNotNil(store.accounts.first { $0.id == "segunda" }?.failure)
        let revision = store.session
        try keychain.forAccount("segunda").save(credential("dos"))
        await signIn.recover("segunda", in: store)
        XCTAssertEqual(store.session, revision)
        XCTAssertEqual(store.garage.vehicles.count, 3)
        XCTAssertTrue(store.accounts.allSatisfy { $0.failure == nil })
        await store.refresh()
        XCTAssertTrue(store.accounts.allSatisfy { $0.isConnected && !$0.isConnecting })
        XCTAssertNotEqual(store.session, revision)
        XCTAssertEqual(store.garage.vehicles.count, 3)
        let file = try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json"))
        try store.importSnapshot(file)
        XCTAssertTrue(store.accounts.isEmpty)
        XCTAssertNil(signIn.restore(in: store))
        XCTAssertEqual(try keychain.accounts().count, 2)
        store.signOut()
        await signIn.restore(in: store)?.value
        XCTAssertEqual(store.garage.vehicles.count, 3)
    }

    func testRememberAccountAndSelectionWithPartialVINAndFIN() async throws {
        let (store, _) = try environment()
        try await connect("uno", in: store)
        try await connect("parcial", in: store)
        store.selected = "COMUN"
        store.selectAccount("parcial", for: "COMUN")
        XCTAssertEqual(store.selected, "F")
        XCTAssertEqual(store.selectedAccount?.id, "parcial")
        XCTAssertEqual(store.garage.vehicles.map(\.id), ["A", "F"])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { SnapshotStore.waitForWrites(); try? FileManager.default.removeItem(at: directory) }
        let reopened = GarageStore(directory: directory, defaults: store.defaults) { cfg, log in
            MercedesService(cfg, session: AccountTransport.session(), log: log)
        }
        try await connect("uno", in: reopened)
        try await connect("parcial", in: reopened)
        XCTAssertEqual(reopened.selected, "F")
        XCTAssertEqual(reopened.selectedAccount?.id, "parcial")
        reopened.removeAccount("parcial")
        XCTAssertEqual(reopened.selected, "COMUN")
        XCTAssertEqual(reopened.selectedAccount?.id, "uno")
    }

    func testExpiredSessionDoesNotDeleteCurrentAccount() async throws {
        let (store, keychain) = try environment()
        var expired = credential("uno")
        expired.expiresAt = .distantPast
        try keychain.save(expired)
        try keychain.forAccount("segunda").save(credential("dos"))
        let signIn = MercedesSignIn(keychain: keychain)
        await signIn.restore(in: store)?.value
        XCTAssertTrue(signIn.canRestore)
        XCTAssertEqual(try keychain.accounts(), ["segunda"])
        XCTAssertEqual(store.accounts.map(\.id), ["segunda"])
        XCTAssertEqual(store.garage.vehicles.map(\.id), ["B", "COMUN"])
        XCTAssertNotNil(store.warning)
    }

    func testLateResponseDoesNotRestoreRemovedAccount() async throws {
        let (store, _) = try environment()
        try await connect("uno", in: store)
        let original = store.session
        var proceed: CheckedContinuation<String, Never>?
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, country: "ES", sessionID: UUID()) {
            await withCheckedContinuation { proceed = $0 }
        }
        let task = Task { try await store.connect(cfg, account: "dos") }
        let limit = ContinuousClock.now + .seconds(3)
        while proceed == nil && ContinuousClock.now < limit { await Task.yield() }
        XCTAssertNotNil(proceed)
        store.removeAccount("dos")
        proceed?.resume(returning: "dos")
        do { try await task.value; XCTFail("Accepted a closed connection") }
        catch is CancellationError {}
        XCTAssertEqual(store.session, original)
        XCTAssertEqual(store.accounts.map(\.id), ["uno"])
        XCTAssertNil(store.account(for: "B"))
    }

    func testIdentifiersInNewRequestsExchangeRefreshAndChannel() async throws {
        let (store, _) = try environment()
        let defaults = store.defaults
        let request = try MercedesAuthRequest()
        let log = RequestLog()
        var app = AppIdentifiers(name: "Prueba", version: "2.0", system: "Sistema", systemVersion: "7", sdk: "5")
        app.save(in: defaults)
        let credential = try await request.exchange("local", session: AccountTransport.session(), log: log, preferences: defaults)
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: "wss://canal.invalid",
                                 country: "ES", sessionID: request.sessionID, preferences: defaults) { try await credential.access() }
        let service = MercedesService(cfg, session: AccountTransport.session(), log: log)
        defer { service.close() }
        _ = try await service.garage()
        XCTAssertEqual(log.calls.map(\.operation), [.tokenExchange, .refresh, .garage])
        for call in log.calls {
            let req = call.request
            XCTAssertEqual(req.value(forHTTPHeaderField: "User-Agent"), "Prueba v2.0, Sistema 7, SDK 5")
            XCTAssertEqual(req.value(forHTTPHeaderField: "ris-os-name"), "Sistema")
            XCTAssertEqual(req.value(forHTTPHeaderField: "ris-os-version"), "7")
            XCTAssertEqual(req.value(forHTTPHeaderField: "ris-sdk-version"), "5")
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-SessionId"), request.sessionID.uuidString)
        }
        app.customUserAgent = "Garaje/3.0"
        app.save(in: defaults)
        let opening = try await service.serviceRequest(XCTUnwrap(cfg.events))
        XCTAssertEqual(opening.value(forHTTPHeaderField: "User-Agent"), app.customUserAgent)
        XCTAssertEqual(opening.value(forHTTPHeaderField: "X-ApplicationName"), "Prueba")
        XCTAssertEqual(opening.value(forHTTPHeaderField: "ris-application-version"), "2.0")
        XCTAssertEqual(opening.value(forHTTPHeaderField: "APP-SESSION-ID"), request.sessionID.uuidString)
        app.name = "inválido\r\nX-Otra: valor"
        XCTAssertFalse(app.isValid)
        app.save(in: defaults)
        XCTAssertEqual(AppIdentifiers.read(from: defaults).name, "Prueba")
        AppIdentifiers().save(in: defaults)
        XCTAssertEqual(AppIdentifiers.read(from: defaults), AppIdentifiers())
    }
}

final class AccountTransport: URLProtocol {
    static func session() -> URLSession {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [AccountTransport.self]
        return URLSession(configuration: options)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let token = request.value(forHTTPHeaderField: "Authorization")
        let first = token == "Bearer uno"
        let data: String
        switch url.lastPathComponent {
        case "token.oauth2":
            data = #"{"access_token":"uno","token_type":"Bearer","expires_in":1,"refresh_token":"rotado"}"#
        case "vehicles":
            if token == "Bearer sinred" {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            if token == "Bearer parcial" {
                data = #"{"assignedVehicles":[{"fin":"F"}]}"#
                break
            }
            data = first
                ? #"{"assignedVehicles":[{"vin":"A","licensePlate":"1234 ABC"},{"vin":"COMUN","fin":"F","licensePlate":"3456 GHI"}]}"#
                : #"{"fleets":[{"bookedVehicles":[{"vin":"B","licensePlate":"2345 DEF"},{"vin":"COMUN","licensePlate":"3456 GHI"}]}]}"#
        case "consumption":
            data = first ? #"{"electric":{"individual":{"avg":11}}}"# : #"{"electric":{"individual":{"avg":22}}}"#
        case "commands": data = #"{"commands":[]}"#
        case "images", "exterior": data = "[]"
        default: data = "{}"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
