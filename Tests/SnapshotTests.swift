import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

@MainActor
final class SnapshotTests: XCTestCase {
    private let suite = "com.merche.pruebas." + UUID().uuidString
    private var directory: URL { FileManager.default.temporaryDirectory.appending(path: suite) }

    private func open(mock: Bool = false) throws -> GarageStore {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = GarageStore(directory: directory, defaults: defaults) { cfg, log in
            let options = URLSessionConfiguration.ephemeral
            options.protocolClasses = mock ? [MockHTTP.self] : [AccountTransport.self]
            return MercedesService(cfg, session: URLSession(configuration: options), log: log)
        }
        addTeardownBlock { @MainActor [directory, suite] in
            store.telemetryHistory.waitForWrites()
            SnapshotStore.waitForWrites()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        return store
    }

    private func connection(_ session: UUID, _ token: String, base: String = "https://seleccion.invalid") throws -> Connection {
        try Connection(base: base, consumption: "https://lecturas.invalid", events: nil, country: "ES",
                       sessionID: session, attributes: "https://atributos.invalid") { token }
    }

    private let wheel = "tirepressure_front_left"
    private let pressure = JSONValue.map(["value": .decimal(2.45), "unit": .string("bar"),
        "metadata": .map(["timestamp": .map(["seconds": .int(100), "nanos": .int(250_000_000)])])])

    func testOfflineStartupBeforeListingAndConsumptionRefresh() async throws {
        let session = UUID()
        let cfg = try connection(session, "uno")
        let firstStore = try open()
        try await firstStore.connect(cfg)
        await firstStore.loadConsumption("COMUN")
        firstStore.selected = "COMUN"
        let future: JSONValue = .map(["extra": .array([.int(0), .bool(false), .null, .string("dato")])])
        firstStore.receive(.init(branch: .typed, sequence: 99, changes: [
            .init(identifier: "F", full: true, readings: [wheel: pressure, "campo_900": future]),
            .init(identifier: "A", full: true, readings: ["odo": .int(15)])]))
        firstStore.receive(.init(branch: .vep, sequence: 4, changes: [
            .init(identifier: "COMUN", full: false, readings: ["campo_900": .bool(false)])]))
        firstStore.telemetryHistory.waitForWrites()
        let second = try open()
        let offline = try Connection(base: "https://seleccion.invalid", consumption: "", events: nil, country: "ES",
                                     sessionID: session) { [weak second] in
            await MainActor.run {
                XCTAssertEqual(second?.selected, "COMUN")
                XCTAssertEqual(second?.data.statusByVehicle["COMUN"]?["campo_900"], future)
                XCTAssertEqual(second?.data.vepByVehicle?["COMUN"]?["campo_900"], .bool(false))
                XCTAssertEqual(second?.selectedAccount?.isConnected, false)
            }
            return "sinred"
        }
        do { try await second.connect(offline); XCTFail("Expected a network failure") } catch is URLError {}
        XCTAssertTrue(second.telemetryStatus?.contains("Estado guardado") == true)
        XCTAssertTrue(second.telemetryStatus?.contains("Sin conexión") == true)
        XCTAssertNil(second.channelStatus)
        XCTAssertFalse(second.controls.connected)
        XCTAssertEqual(second.data.statusByVehicle["A"]?["odo"], .int(15))
        XCTAssertEqual(second.data.consumptionByVehicle["COMUN"]?.electric?.individual?.avg, 11)
        XCTAssertNotNil(second.cachedConsumption)
        XCTAssertEqual(second.historyRevision, 0)
        let total = try await second.telemetryHistory.summary(for: ["COMUN": ["COMUN"]])
        XCTAssertEqual(total["COMUN"]?.readings, 3)

        try await second.connect(cfg)
        XCTAssertEqual(second.data.statusByVehicle["COMUN"]?[wheel], pressure)
        await second.loadConsumption("COMUN")
        XCTAssertNil(second.cachedConsumption)
        XCTAssertEqual(second.log.calls.filter { $0.operation == .consumption }.count, 1)
        second.receive(.init(branch: .typed, sequence: 1, changes: [
            .init(identifier: "COMUN", full: false, readings: ["soc": .int(0)])]))
        await second.refresh()
        XCTAssertEqual(second.data.statusByVehicle["COMUN"]?["soc"], .int(0))
        XCTAssertEqual(second.data.statusByVehicle["COMUN"]?[wheel], pressure)
        XCTAssertNil(second.channelStatus)
        XCTAssertNotNil(second.cachedConsumption)
    }

    func testFirstUpdateRestoresPressuresAndCombinesTenAttributes() async throws {
        let store = try open(mock: true)
        let session = UUID()
        let cfg = try connection(session, "prueba")
        let wheels = ["tirepressure_front_left", "tirepressure_front_right", "tirepressure_rear_left", "tirepressure_rear_right"]
        func entry(_ key: String, _ value: JSONValue, branch: String = "Tipada", unitSymbol: String = "bar") -> HistoryEntry {
            .init(vehicle: "F2", name: "Prueba", branch: branch, key: key, unitSymbol: unitSymbol, value: value, number: nil, segment: UUID())
        }
        store.telemetryHistory.save([entry(wheel, .int(235), unitSymbol: "kPa")], at: Date(timeIntervalSince1970: 90)) { _ in XCTFail() }
        store.telemetryHistory.save(wheels.map { entry($0, pressure) } + [
            entry("soc", .int(50)), entry("soc", .int(70), branch: "VEP"), entry("campo_400", .bool(false))
        ], at: Date(timeIntervalSince1970: 101)) { _ in XCTFail() }
        store.telemetryHistory.waitForWrites()
        store.prepareAccount("Mercedes me", restoreHistory: true)
        try await store.connect(cfg)
        store.selected = "V2"
        XCTAssertEqual(store.historyRevision, 0)
        XCTAssertNil(store.channelStatus)
        XCTAssertEqual(store.data.statusByVehicle["V2"]?["soc"], .int(50))
        await store.loadInitialState("V2", delay: .zero)
        XCTAssertEqual(store.data.statusByVehicle["V2"]?["soc"]?.object?["value"], .int(0))
        var partialResults = Dictionary(uniqueKeysWithValues: (1...9).map { ("otra_\($0)", JSONValue.int(Int64($0))) })
        partialResults["soc"] = .map(["value": .int(8), "metadata": .map(["timestamp": .map(["seconds": .int(122)])])])
        store.receive(.init(branch: .typed, sequence: 3, changes: [
            .init(identifier: "F2", full: false, readings: partialResults)]))
        XCTAssertTrue(store.telemetryStatus?.contains("lecturas guardadas") == true)
        let reopened = try open(mock: true)
        try await reopened.connect(cfg)
        let data = try XCTUnwrap(reopened.data.statusByVehicle["V2"])
        XCTAssertEqual(data.count, 15)
        XCTAssertEqual(data["soc"]?.object?["value"], .int(0))
        XCTAssertEqual(data["campo_400"], .bool(false))
        XCTAssertEqual(reopened.data.vepByVehicle?["V2"]?["soc"], .int(70))
        for key in wheels {
            XCTAssertEqual(data[key], pressure)
            XCTAssertEqual(data[key].map { Reading($0).observedAt }, Date(timeIntervalSince1970: 100.25))
        }
        let rows = SignalRow.create(typedReadings: data, vep: [:], selection: .presentKeys)
        let cards = VehicleCards(vehicle: try XCTUnwrap(reopened.vehicle), fields: rows, consumption: nil)
        XCTAssertEqual(cards.rows.filter { wheels.contains($0.key) }.count, 4)
        XCTAssertEqual(reopened.historyRevision, 0)
        XCTAssertTrue(reopened.series(vehicle: "V2", branch: .typed, key: wheel).isEmpty)
        reopened.receive(.init(branch: .typed, sequence: 1, changes: [
            .init(identifier: "V2", full: true, readings: ["odo": .int(10)])]))
        let third = try open(mock: true)
        third.prepareAccount("Mercedes me", restoreHistory: true)
        try await third.connect(cfg)
        XCTAssertEqual(third.data.statusByVehicle["V2"], ["odo": .int(10)])
        XCTAssertEqual(third.data.vepByVehicle?["V2"]?["soc"], .int(70))
    }

    func testSharedAccountsFileAndSignOutAreIsolated() async throws {
        let store = try open()
        let one = try connection(UUID(), "uno")
        let two = try connection(UUID(), "dos")
        try await store.connect(one, account: "primera")
        try await store.connect(two, account: "segunda")
        store.selected = "COMUN"
        for (account, value) in [("primera", 1), ("segunda", 2)] {
            store.receive(.init(branch: .vep, sequence: 55, changes: [
                .init(identifier: "COMUN", full: true, readings: ["soc": .int(Int64(value))])]), account: account)
        }
        store.selectAccount("segunda", for: "COMUN")
        let sample = try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json"))
        try store.importSnapshot(sample)
        let isOpen = try open()
        XCTAssertEqual(isOpen.source, .file(sample.lastPathComponent))
        isOpen.signOut()
        try await isOpen.connect(one, account: "primera")
        try await isOpen.connect(two, account: "segunda")
        XCTAssertEqual(isOpen.data.vepByVehicle?["COMUN"]?["soc"], .int(2))
        isOpen.receive(.init(branch: .vep, sequence: 1, changes: [
            .init(identifier: "COMUN", full: false, readings: ["soc": .int(3)])]), account: "segunda")
        isOpen.removeAccount("segunda")
        XCTAssertEqual(isOpen.data.vepByVehicle?["COMUN"]?["soc"], .int(1))
        let next = try open()
        try await next.connect(two, account: "segunda")
        XCTAssertNil(next.data.vepByVehicle)
        try await next.connect(one, account: "primera")
        next.selectAccount("primera", for: "COMUN")
        XCTAssertEqual(next.data.vepByVehicle?["COMUN"]?["soc"], .int(1))
        try await next.connect(connection(UUID(), "uno"), account: "primera")
        XCTAssertNil(next.data.vepByVehicle?["COMUN"])
    }

    func testIdentifierChangeAndRemovalDoNotRestoreOldSignals() async throws {
        let store = try open(mock: true)
        let session = UUID()
        let cfg = try connection(session, "prueba")
        try await store.connect(cfg)
        store.selected = "V2"
        store.receive(.init(branch: .typed, sequence: 7, changes: [
            .init(identifier: "V2", full: true, readings: [wheel: pressure])]))
        try await store.connect(connection(session, "prueba", base: "https://seleccion.invalid/parcial"))
        XCTAssertEqual(store.selected, "F2")
        XCTAssertEqual(store.data.statusByVehicle["F2"]?[wheel], pressure)
        XCTAssertNil(store.data.statusByVehicle["V2"])
        try await store.connect(cfg)
        XCTAssertEqual(store.data.statusByVehicle["V2"]?[wheel], pressure)
        try await store.connect(connection(session, "prueba", base: "https://garaje.invalid"))
        let newStore = try open(mock: true)
        newStore.prepareAccount("Mercedes me", restoreHistory: true)
        try await newStore.connect(cfg)
        XCTAssertNil(newStore.data.statusByVehicle["V2"])
    }

    func testCorruptSnapshotDoesNotBlockListingOrContainCredentials() async throws {
        let store = try open()
        let session = UUID()
        let cfg = try connection(session, "credencial-provisional")
        try await store.connect(cfg)
        SnapshotStore.waitForWrites()
        let dir = directory.appending(path: "Instantaneas")
        let url = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("credencial-provisional"))
        XCTAssertFalse(json.contains(session.uuidString))
        try Data("{".utf8).write(to: url, options: .atomic)
        let repairedValue = try open()
        try await repairedValue.connect(cfg)
        XCTAssertTrue(repairedValue.warning?.contains("copia local") == true)
        XCTAssertTrue(repairedValue.selectedAccount?.isConnected == true)
        let restoredValue = try open()
        try await restoredValue.connect(cfg)
        XCTAssertNil(restoredValue.warning)
    }

    func testAttributePollingKeepsConnectionAndStopsOnVehicleChange() async throws {
        XCTAssertEqual(MercedesTiming.start, .seconds(1))
        XCTAssertEqual(MercedesTiming.attributes, .seconds(900))
        XCTAssertEqual(MercedesTiming.ping, .seconds(6))
        for i in 0..<5 {
            XCTAssertEqual(MercedesTiming.reconnectDelay(URLError(.networkConnectionLost), attempts: i), .seconds(5))
        }
        XCTAssertNil(MercedesTiming.reconnectDelay(URLError(.timedOut), attempts: 5))
        XCTAssertNil(MercedesTiming.reconnectDelay(AppError.http(403), attempts: 0))
        XCTAssertNil(MercedesTiming.reconnectDelay(CancellationError(), attempts: 0))
        let store = try open(mock: true)
        let cfg = try connection(UUID(), "prueba")
        try await store.connect(cfg)
        store.selected = "V2"
        let revision = store.session
        var timestamps: [ContinuousClock.Instant] = []
        await store.monitorStatus("V2", start: .zero) { next in
            timestamps.append(next)
            if timestamps.count == 2 {
                store.receive(.init(branch: .typed, sequence: 1, changes: [
                    .init(identifier: "V2", full: false, readings: [self.wheel: self.pressure])]))
            }
            if timestamps.count == 3 { store.selected = "V1" }
            if timestamps.count > 3 { XCTFail(); throw CancellationError() }
        }
        XCTAssertEqual(timestamps.count, 3)
        XCTAssertEqual(timestamps[1] - timestamps[0], .seconds(900))
        XCTAssertEqual(store.session, revision)
        XCTAssertEqual(store.log.calls.map(\.operation), [.garage, .status, .status, .status])
        XCTAssertEqual(store.data.statusByVehicle["V2"]?[wheel], pressure)
        XCTAssertEqual(store.channelStatus, nil)
        store.selected = "V2"
        XCTAssertEqual(store.channelStatus, "Telemetría recibida")
    }

    func testRetryAfterOfflineStartupKeepsDataVisible() async throws {
        let session = UUID()
        let firstStore = try open()
        try await firstStore.connect(connection(session, "uno"))
        firstStore.receive(.init(branch: .typed, sequence: 1, changes: [
            .init(identifier: "A", full: false, readings: [wheel: pressure])]))
        let store = try open()
        var available = false
        let cfg = try Connection(base: "https://seleccion.invalid", consumption: "", events: nil,
                                 country: "ES", sessionID: session) { available ? "uno" : "sinred" }
        do { try await store.connect(cfg); XCTFail() } catch is URLError {}
        let start = ContinuousClock.now
        await store.monitorStatus("A") { next in
            guard !available else { XCTFail(); throw CancellationError() }
            XCTAssertGreaterThanOrEqual(next - start, .seconds(900))
            XCTAssertEqual(store.data.statusByVehicle["A"]?[self.wheel], self.pressure)
            available = true
        }
        XCTAssertTrue(store.selectedAccount?.isConnected == true)
        XCTAssertEqual(store.data.statusByVehicle["A"]?[wheel], pressure)
        XCTAssertEqual(store.log.calls.map(\.operation), [.garage, .garage])
    }
}
