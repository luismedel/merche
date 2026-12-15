import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

@MainActor
final class HistoryTests: XCTestCase {
    func testReceiptPersistenceAndFilters() async throws {
        let suite = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockHTTP.self]
        let store = GarageStore(directory: directory, defaults: defaults) { cfg, log in
            MercedesService(cfg, session: URLSession(configuration: options), log: log)
        }
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, token: "prueba", country: "es")
        try await store.connect(cfg)
        let v = try XCTUnwrap(store.vehicle)
        let start = Date(timeIntervalSince1970: 1796987100)
        func send(_ n: Int, _ value: JSONValue, branch: StatusEvent.Branch = .typed, id: String? = nil) {
            store.receive(.init(branch: branch, sequence: Int64(n), changes: [
                .init(identifier: id ?? v.id, full: false, readings: ["nueva": value])
            ]), at: start.addingTimeInterval(Double(n)))
        }
        func measurement(_ n: Int64, _ unitSymbol: String) -> JSONValue {
            .map(["value": .int(n), "unit": .string(unitSymbol), "status": .string("VALUE_SET")])
        }
        for i in 0..<150 { send(i, measurement(Int64(i), "km")) }
        send(149, measurement(999, "km"))
        send(150, measurement(10, "mi"))
        send(151, measurement(151, "km"))
        send(152, measurement(152, "km"), id: "ajeno")
        let composite = JSONValue.map(["lista": .array([.bool(false), .null]), "campo_900": .string("futuro")])
        send(0, composite, branch: .vep)
        store.signOut()
        store.telemetryHistory.waitForWrites()
        let file = TelemetryHistory(directory: directory)
        let vehicles = try await file.vehicles()
        XCTAssertEqual(vehicles.map(\.id), [v.id])
        let signals = try await file.signals(for: v.id)
        XCTAssertEqual(signals.count, 3)
        let km = try XCTUnwrap(signals.first { $0.unitSymbol == "km" })
        let allValues = try await file.loadPeriod(km, range: nil)
        XCTAssertEqual(allValues.numericCount, 151)
        XCTAssertEqual(allValues.points.first?.value, 0)
        XCTAssertEqual(allValues.points.last?.value, 151)
        XCTAssertNotEqual(allValues.points.first?.segment, allValues.points.last?.segment)
        XCTAssertTrue(allValues.hasMoreChanges)
        let range = start.addingTimeInterval(10)...start.addingTimeInterval(12)
        let three = try await file.loadPeriod(km, range: range)
        XCTAssertEqual(three.points.map(\.value), [10, 11, 12])
        XCTAssertEqual(three.changes.map(\.value), [measurement(12, "km"), measurement(11, "km"), measurement(10, "km")])
        let empty = try await file.loadPeriod(km, range: Date.distantPast...start.addingTimeInterval(-1))
        XCTAssertTrue(empty.changes.isEmpty)
        let vep = try XCTUnwrap(signals.first { $0.branch == "VEP" })
        let text = try await file.loadPeriod(vep, range: nil)
        XCTAssertEqual(text.changes.first?.value, composite)
        XCTAssertTrue(text.points.isEmpty)
        let others = try await file.signals(for: "ajeno")
        XCTAssertTrue(others.isEmpty)
    }

    func testReceivedSignalsFilterBeforeCountingPlottingAndPaging() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TelemetryHistory(directory: directory)
        let segment = UUID(), date = Date.now
        let missing = JSONValue.map(["int_value": .int(85), "display_value": .string("No recibida")])
        let notAvailable = JSONValue.map(["status": .int(4), "int_value": .int(85)])
        for (i, value) in [JSONValue.int(0), .int(20), missing, notAvailable].enumerated() {
            let entry = HistoryEntry(vehicle: "A", name: "A", branch: "VEP", key: "soc", unitSymbol: "%",
                                     value: value, number: value.number ?? 85, segment: segment)
            file.save([entry], at: date.addingTimeInterval(Double(i))) { XCTFail($0.localizedDescription) }
        }
        let signals = try await file.signals(for: "A")
        let seriesData = try XCTUnwrap(signals.first)
        let page = try await file.loadPeriod(seriesData, range: nil, changeLimit: 1, receivedOnly: true)
        XCTAssertEqual(page.changes.map(\.value), [.int(20)])
        XCTAssertTrue(page.hasMoreChanges)
        let receivedItems = try await file.loadPeriod(seriesData, range: nil, changeLimit: 2, receivedOnly: true)
        XCTAssertEqual(receivedItems.points.map(\.value), [0, 20])
        XCTAssertEqual(receivedItems.numericCount, 2)
        XCTAssertEqual(receivedItems.changes.map(\.value), [.int(20), .int(0)])
        XCTAssertFalse(receivedItems.hasMoreChanges)
        let full = try await file.loadPeriod(seriesData, range: nil)
        XCTAssertEqual(full.changes.map(\.value), [notAvailable, missing, .int(20), .int(0)])
    }

    func testDensePeriodPreservesExtremesAndFullDetail() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TelemetryHistory(directory: directory)
        let segment = UUID(), date = Date.now
        let batch = (0..<1200).map { i in
            let value = i == 731 ? 800 : i == 730 ? -50 : 2
            return HistoryEntry(vehicle: "A", name: "A", branch: "VEP", key: "nueva", unitSymbol: "",
                                value: .int(Int64(value)), number: Double(value), segment: segment)
        }
        file.save(batch, at: date) { XCTFail($0.localizedDescription) }
        let signals = try await file.signals(for: "A")
        let seriesData = try XCTUnwrap(signals.first)
        let period = try await file.loadPeriod(seriesData, range: nil, changeLimit: 1200)
        XCTAssertEqual(period.numericCount, 1200)
        XCTAssertEqual(period.points.map(\.value), [2, -50, 800, 2])
        XCTAssertEqual(period.changes.count, 1200)
        XCTAssertFalse(period.hasMoreChanges)
    }

    func testRangesAndBranchesByVehicle() async throws {
        let date = Date(timeIntervalSince1970: 1800)
        XCTAssertEqual(HistoryRange.hour.bounds(now: date, fromTime: date, untilTime: date),
                       date.addingTimeInterval(-3600)...date)
        XCTAssertNil(HistoryRange.all.bounds(now: date, fromTime: date, untilTime: date))
        let minute = try XCTUnwrap(HistoryRange.dates.bounds(now: date, fromTime: date, untilTime: date))
        XCTAssertTrue(minute.contains(date.addingTimeInterval(59.99)))
        XCTAssertFalse(minute.contains(date.addingTimeInterval(60)))

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = TelemetryHistory(directory: directory)
        func entry(_ v: String, _ number: Int64) -> HistoryEntry {
            .init(vehicle: v, name: "Modelo", branch: "Tipada", key: "nueva", unitSymbol: "%",
                  value: .int(number), number: Double(number), segment: UUID())
        }
        file.save([entry("A", 0), entry("B", 75)], at: date) { XCTFail($0.localizedDescription) }
        for (id, number) in [("A", 0.0), ("B", 75.0)] {
            let signals = try await file.signals(for: id)
            let seriesData = try XCTUnwrap(signals.first)
            let period = try await file.loadPeriod(seriesData, range: nil)
            XCTAssertEqual(period.points.map(\.value), [number])
            XCTAssertEqual(period.domain, date...date)
        }
    }
}
