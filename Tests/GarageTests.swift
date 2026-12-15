import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

final class GarageTests: XCTestCase {
    func sample() throws -> Snapshot {
        let url = try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json"))
        return try Snapshot.read(Data(contentsOf: url))
    }

    func testGarageAndConsumption() throws {
        let s = try sample()
        XCTAssertEqual(s.garage.vehicles.map(\.id), ["DEMO-G", "DEMO-EQE"])
        XCTAssertEqual(s.consumptionByVehicle["DEMO-EQE"]?.electric?.individual?.avg, 16.8)
        XCTAssertNil(s.consumptionByVehicle["DEMO-EQE"]?.liquid)
        XCTAssertEqual(s.consumptionByVehicle["DEMO-G"]?.liquid?.unit, "l/100km")
        let measurement = Reading(try XCTUnwrap(s.statusByVehicle["DEMO-EQE"]?["soc"]))
        XCTAssertEqual(measurement.validValue, 72)
        XCTAssertNotNil(measurement.observedAt)
    }

    func testSharedFINPreservesDetailsFromBothLists() throws {
        let json = """
        {"assignedVehicles":[{"fin":"F1","carline":"Modelo","licensePlate":"  ",
          "salesRelatedInformation":{"paint":{"code":"001"}}},{"vin":"V2"}],
         "fleets":[{"bookedVehicles":[{"vin":"V1","fin":"F1","licensePlate":" 1234 DEM ",
          "salesRelatedInformation":{"paint":{"description":"Azul"}},"campoNuevo":false}]}]}
        """
        let garage = try JSONDecoder().decode(Garage.self, from: Data(json.utf8))
        XCTAssertEqual(garage.vehicles.map(\.id), ["V1", "V2"])
        let car = try XCTUnwrap(garage.vehicles.first)
        XCTAssertEqual(car.licensePlate, "1234 DEM")
        XCTAssertEqual(car.name, "Modelo")
        XCTAssertEqual(car.model.description, "Modelo")
        XCTAssertEqual(car.model.color, "Azul")
        XCTAssertEqual(car.fields["campoNuevo"], .bool(false))
        XCTAssertEqual(car.fields["salesRelatedInformation"]?.object?["paint"],
                       .map(["code": .string("001"), "description": .string("Azul")]))
        XCTAssertNil(garage.vehicles.last?.licensePlate)
        let recoveredValue = try JSONDecoder().decode(Garage.self, from: JSONEncoder().encode(garage))
        XCTAssertEqual(recoveredValue.vehicles.first?.fields, car.fields)
    }

    func testModelWithDescriptionAndFactoryCode() throws {
        let json = """
        {"carline":"295","salesRelatedInformation":{
          "baumuster":{"baumusterDescription":" EQE 350+ ","baumuster":" 029501 "},
          "line":{"description":" AMG Line "},"paint":{"description":"Azul espectral","code":"970"},
          "upholstery":{"description":"Cuero negro"}}}
        """
        let car = try JSONDecoder().decode(Vehicle.self, from: Data(json.utf8))
        let model = car.model
        XCTAssertEqual(VehicleFamily(car), .eq)
        XCTAssertEqual(model.description, "EQE 350+")
        XCTAssertEqual(model.code, "029501")
        XCTAssertEqual(model.trimLevel, "AMG Line")
        XCTAssertEqual(model.color, "Azul espectral")
        XCTAssertEqual(model.upholstery, "Cuero negro")
    }

    func testPartialModelDoesNotUseNumberAsTitle() {
        let model = Vehicle(fields: ["carline": .string(" 206.016 "), "salesRelatedInformation": .map([
            "baumuster": .map(["baumusterDescription": .string(" ")]),
            "paint": .map(["code": .string("001")]), "line": .null,
            "upholstery": .map(["description": .string("  ")])
        ])]).model
        XCTAssertEqual(model.description, "Vehículo")
        XCTAssertEqual(model.code, "206.016")
        XCTAssertNil(model.trimLevel)
        XCTAssertNil(model.color)
        XCTAssertNil(model.upholstery)
        let alternative = Vehicle(fields: ["model": .string("C 220 d"), "modelId": .int(206016)]).model
        XCTAssertEqual(alternative.description, "C 220 d")
        XCTAssertEqual(alternative.code, "206016")
        XCTAssertNil(Vehicle(fields: ["carline": .string("Clase G")]).model.code)
    }

    func testLocationByVehicleAndBranch() throws {
        var s = try sample()
        let id = "DEMO-G"
        let initial = try XCTUnwrap(s.location(for: id))
        XCTAssertEqual(initial.latitude, 40.4154)
        XCTAssertEqual(initial.longitude, -3.7074)
        XCTAssertEqual(initial.observedAt, Date(timeIntervalSince1970: 1796987100))
        XCTAssertEqual(initial.heading, 62)
        XCTAssertNil(s.location(for: "DEMO-EQE"))

        let zero = JSONValue.map(["double_value": .decimal(0), "status": .int(0), "timestamp_in_ms": .int(1796987101000)])
        s.vepByVehicle = [id: ["positionLat": zero, "positionLong": zero]]
        XCTAssertEqual(s.location(for: id)?.latitude, 0)
        XCTAssertEqual(s.location(for: id)?.observedAt, Date(timeIntervalSince1970: 1796987101))

        s.vepByVehicle?[id]?["positionLong"] = nil
        XCTAssertEqual(s.location(for: id), initial)
        s.statusByVehicle[id]?["position_lat"] = nil
        XCTAssertNil(s.location(for: id))
    }

    func testLocationDiscardsInvalidReadings() {
        func reading(_ value: Double, status: String = "VALUE_SET", seconds: Int64 = 10) -> JSONValue {
            .map(["value": .decimal(value), "metadata": .map([
                "status": .string(status), "timestamp": .map(["seconds": .int(seconds)])
            ])])
        }
        XCTAssertNil(VehicleLocation(latitude: reading(91), longitude: reading(0)))
        XCTAssertNil(VehicleLocation(latitude: reading(0), longitude: reading(-181)))
        XCTAssertNil(VehicleLocation(latitude: reading(.nan), longitude: reading(0)))
        XCTAssertNil(VehicleLocation(latitude: reading(5, status: "INVALID"), longitude: reading(0)))
        XCTAssertNil(VehicleLocation(latitude: reading(5), longitude: reading(0, seconds: 11)))
    }

    func testHeadingInPerVehicleDeltas() throws {
        let id = "DEMO-G"
        var s = try sample()
        s.vepByVehicle = [id: ["positionHeading": .map(["doubleValue": .int(0), "timestampInMs": .int(1796987101000)])]]
        XCTAssertEqual(s.location(for: id)?.heading, 0)
        s.statusByVehicle[id]?["position_heading"] = .map(["value": .int(270), "metadata": .map([
            "timestamp": .map(["seconds": .int(1796987102)])])])
        XCTAssertEqual(s.location(for: id)?.heading, 270)
        s.vepByVehicle = ["DEMO-EQE": ["position_heading": .map(["double_value": .int(180)])]]
        for raw in [JSONValue.map(["value": .int(45), "status": .string("NOT_AVAILABLE")]),
                    .map(["value": .int(-1)]), .map(["value": .int(361)]), .map(["value": .decimal(.nan)])] {
            s.statusByVehicle[id]?["position_heading"] = raw
            let position = try XCTUnwrap(s.location(for: id))
            XCTAssertNil(position.heading)
        }
    }

    func testAllBinaryAndVEPFields() throws {
        let fixture = try XCTUnwrap(Bundle.fixtures.url(forResource: "telemetry", withExtension: "pb"))
        let events = try StatusEvent.read(Data(contentsOf: fixture))
        XCTAssertEqual(events.count, 2)
        let typedReadings = try XCTUnwrap(events.first { $0.branch == .typed }?.changes.first?.readings)
        XCTAssertEqual(Set(typedReadings.keys), Set(Schema.catalog.keys))
        XCTAssertEqual(typedReadings.count, 275)
        XCTAssertEqual(typedReadings["tirepressure_front_left"]?.object?["value"], .decimal(2.45))
        let legacy = try XCTUnwrap(events.first { $0.branch == .vep }?.changes.first?.readings)
        let future = try XCTUnwrap(legacy["futureSignal"]?.object)
        XCTAssertEqual(future.count, 83)
        XCTAssertNotNil(future["charge_programs_value"]?.object?["charge_program_parameters"])
        let rows = SignalRow.create(typedReadings: typedReadings, vep: legacy, selection: .presentKeys)
        XCTAssertEqual(rows.count, 276)
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(Schema.types.count, 440)
    }

    func testTelemetryAndControlAcknowledgementsWithoutReadings() throws {
        let control = try GarageFrame(Data([0x92, 0x01, 0]))
        XCTAssertTrue(control.requestsPending)
        XCTAssertTrue(control.events.isEmpty)
        let typed = StatusEvent(branch: .typed, sequence: 150, changes: [])
        let vep = StatusEvent(branch: .vep, sequence: 0, changes: [])
        XCTAssertEqual(typed.acknowledgment, Data([0xe2, 1, 3, 8, 0x96, 1]))
        XCTAssertEqual(vep.acknowledgment, Data([0xb2, 1, 2, 8, 0]))
        XCTAssertNil(StatusEvent(branch: .typed, sequence: nil, changes: []).acknowledgment)
    }

    func testBinaryQueryValidatesVehicleAndPreservesNewFields() throws {
        let car = Vehicle(fields: ["vin": .string("V2"), "fin": .string("F2")])
        let header = CommandProtobuf.block(1, Data("F2".utf8)) + CommandProtobuf.integer(2, 1)
        let field = CommandProtobuf.integer(300, 9)
        let change = try XCTUnwrap(StatusChange.readQuery(header + field, for: car))
        XCTAssertEqual(change.identifier, "V2")
        XCTAssertFalse(change.full)
        XCTAssertEqual(change.readings, ["campo_300": .int(9)])
        XCTAssertNil(try StatusChange.readQuery(header, for: car))
        XCTAssertThrowsError(try StatusChange.readQuery(field, for: car))
        XCTAssertThrowsError(try StatusChange.readQuery(CommandProtobuf.block(1, Data("V3".utf8)) + field, for: car))
        XCTAssertThrowsError(try StatusChange.readQuery(header + Data([0x80]), for: car))
    }

    @MainActor private func queryGarage() throws -> GarageStore {
        let suite = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = GarageStore(directory: directory, defaults: defaults) { cfg, log in
            let options = URLSessionConfiguration.ephemeral
            options.protocolClasses = [MockHTTP.self]
            return MercedesService(cfg, session: URLSession(configuration: options), log: log)
        }
        addTeardownBlock { @MainActor in
            store.signOut()
            store.telemetryHistory.waitForWrites()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        return store
    }

    @MainActor func testPerVehicleStatusQueryPrefersChannel() async throws {
        let store = try queryGarage()
        let cfg = try Connection(base: "https://seleccion.invalid", consumption: "", events: nil, country: "ES",
                                 sessionID: UUID(), attributes: "https://atributos.invalid") { "prueba" }
        try await store.connect(cfg)
        store.receive(.init(branch: .typed, sequence: 1, changes: [
            .init(identifier: "V1", full: true, readings: ["soc": .int(80)])
        ]))
        await store.loadInitialState("V1", delay: .zero)
        XCTAssertEqual(store.log.calls.count, 1)
        store.selected = "V2"
        XCTAssertNil(store.channelStatus)
        store.receive(.init(branch: .typed, sequence: 2, changes: [
            .init(identifier: "F2", full: false, readings: ["fin_or_vin": .string("F2")]),
            .init(identifier: "ajeno", full: true, readings: ["soc": .int(33)])
        ]))
        XCTAssertNil(store.channelStatus)
        await store.loadInitialState("V2", delay: .zero)
        let reading = Reading(try XCTUnwrap(store.data.statusByVehicle["V2"]?["soc"]))
        XCTAssertEqual(reading.value, 0)
        XCTAssertEqual(reading.observedAt, Date(timeIntervalSince1970: 123))
        XCTAssertEqual(store.data.statusByVehicle["V1"]?["soc"], .int(80))
        XCTAssertTrue(store.telemetryStatus?.contains("parcial") == true)
        XCTAssertNil(store.channelStatus)
        XCTAssertEqual(store.log.calls.last?.displayPath, "/v1/vehicle/{VIN o FIN}/vehicleattributes")
        await store.loadInitialState("V2", delay: .zero)
        XCTAssertEqual(store.log.calls.map(\.operation), [.garage, .status])
        store.receive(.init(branch: .typed, sequence: 3, changes: [
            .init(identifier: "F2", full: true, readings: ["odo": .int(5)])
        ]))
        XCTAssertEqual(store.channelStatus, "Telemetría recibida")
        let status = try XCTUnwrap(store.telemetryStatus)
        XCTAssertTrue(status.hasPrefix("Recibido "))
        XCTAssertFalse(status.contains("Telemetría recibida"))
        XCTAssertEqual(store.data.statusByVehicle["V2"], ["odo": .int(5)])
    }

    @MainActor func testInFlightQueryDiscardsResultAfterAccountChangeOrChannelUpdate() async throws {
        for switchAccount in [false, true] {
            let store = try queryGarage()
            let cfg = try Connection(base: "https://seleccion.invalid", consumption: "", events: nil, country: "ES",
                                     sessionID: UUID(), attributes: "https://atributos.invalid") { [weak store] in
                // Trigger the change while requesting access for the attribute query.
                await MainActor.run {
                    guard let store, store.selected == "V2" else { return }
                    if switchAccount {
                        store.selectAccount("dos", for: "V2")
                    } else {
                        store.receive(.init(branch: .typed, sequence: 1, changes: [
                            .init(identifier: "V2", full: true, readings: ["soc": .int(42)])
                        ]))
                    }
                }
                return "prueba"
            }
            try await store.connect(cfg, account: "uno")
            try await store.connect(cfg, account: "dos")
            store.selected = "V2"
            let log = store.log
            await store.loadInitialState("V2", delay: .zero)
            XCTAssertEqual(log.calls.last?.operation, .status)
            XCTAssertEqual(log.calls.last?.httpCode, 200)
            if switchAccount {
                XCTAssertEqual(store.selectedAccount?.id, "dos")
                XCTAssertNil(store.data.statusByVehicle["V2"])
                store.selectAccount("uno", for: "V2")
                XCTAssertNil(store.data.statusByVehicle["V2"])
                XCTAssertEqual(store.historyRevision, 0)
            } else {
                XCTAssertEqual(store.data.statusByVehicle["V2"]?["soc"], .int(42))
                XCTAssertEqual(store.historyRevision, 1)
            }
        }
    }

    func testUnknownFieldsAndTruncation() throws {
        // PushMessage.24 > updates.2 > map.value.2 > unknown field 300 (varint 9).
        let fields = Data([0xc2,1,14,0x12,12,0x0a,4,0x54,0x45,0x53,0x54,0x12,4,0xe0,0x12,9,0x80])
        XCTAssertThrowsError(try StatusEvent.read(fields))
        let isValid = Data([0xc2,1,13,0x12,11,0x0a,4,0x54,0x45,0x53,0x54,0x12,3,0xe0,0x12,9])
        XCTAssertEqual(try StatusEvent.read(isValid).first?.changes.first?.readings["campo_300"], .int(9))
        XCTAssertNoThrow(try StatusEvent.read(Data()))
        XCTAssertThrowsError(try StatusEvent.read(Data([0x80])))
    }

    @MainActor func testDeltasAndAtomicImport() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let domain = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { try? FileManager.default.removeItem(at: dir); prefs.removePersistentDomain(forName: domain) }
        let store = GarageStore(directory: dir, defaults: prefs)
        XCTAssertEqual(store.source, .empty)
        XCTAssertTrue(store.data.garage.vehicles.isEmpty)
        XCTAssertNil(store.selected)
        XCTAssertNil(store.warning)
        let url = try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json"))
        try store.importSnapshot(url)
        store.selected = "DEMO-EQE"
        let reload = GarageStore(directory: dir, defaults: prefs)
        XCTAssertEqual(reload.source, .file(url.lastPathComponent))
        XCTAssertEqual(reload.vehicle?.id, "DEMO-EQE")
        let bad = dir.appending(path: "malo.json")
        try Data("{}".utf8).write(to: bad)
        XCTAssertThrowsError(try store.importSnapshot(bad))
        XCTAssertEqual(store.data.garage.vehicles.count, 2)
        let id = "DEMO-EQE"
        for (n,v) in [(2,0),(1,55)] {
            let field = JSONValue.map(["value": .int(Int64(v)), "status": .string("VALUE_SET")])
            store.receive(.init(branch: .typed, sequence: Int64(n), changes: [.init(identifier: id, full: false, readings: ["soc":field])]))
        }
        XCTAssertEqual(Reading(store.data.statusByVehicle[id]!["soc"]!).validValue, 0)
        XCTAssertNotNil(store.data.statusByVehicle[id]?["odo"])
        store.receive(.init(branch: .typed, sequence: 3, changes: [.init(identifier: id, full: true, readings: [:])]))
        XCTAssertEqual(store.data.statusByVehicle[id]?.count, 0)
        XCTAssertNotNil(store.data.vepByVehicle?[id]?["demoChargingProfile"])
        XCTAssertNotNil(store.data.statusByVehicle["DEMO-G"]?["odo"])
        store.signOut()
        XCTAssertEqual(store.source, .empty)
        XCTAssertNil(store.selected)
        XCTAssertTrue(store.data.statusByVehicle.isEmpty)
        XCTAssertTrue(store.data.consumptionByVehicle.isEmpty)
        XCTAssertEqual(GarageStore(directory: dir, defaults: prefs).source, .empty)
    }

    @MainActor func testServiceGarageRestoresLastVehicle() async throws {
        let suite = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        func open() -> GarageStore {
            GarageStore(directory: directory, defaults: defaults) { cfg, log in
                let options = URLSessionConfiguration.ephemeral
                options.protocolClasses = [MockHTTP.self]
                return MercedesService(cfg, session: URLSession(configuration: options), log: log)
            }
        }
        func connection(_ base: String) throws -> Connection {
            try Connection(base: base, consumption: "", events: nil, token: "prueba", country: "ES")
        }
        let full = try connection("https://seleccion.invalid")
        let initial = open()
        try await initial.connect(full)
        XCTAssertEqual(initial.vehicle?.id, "V1")
        initial.selected = "V2"

        let reopened = open()
        XCTAssertNil(reopened.selected)
        try await reopened.connect(connection("https://seleccion.invalid/parcial"))
        XCTAssertEqual(reopened.vehicle?.id, "F2")
        await reopened.refresh()
        XCTAssertEqual(reopened.vehicle?.id, "F2")

        let next = open()
        try await next.connect(full)
        XCTAssertEqual(next.vehicle?.id, "V2")
        try await next.connect(connection("https://garaje.invalid"))
        XCTAssertEqual(next.vehicle?.id, "V1")
        let afterRemoval = open()
        try await afterRemoval.connect(full)
        XCTAssertEqual(afterRemoval.vehicle?.id, "V1")
    }

    func testReceivedUnitsInTelemetryAndConsumption() {
        func row(_ fields: [String: JSONValue], key: String = "soc", branch: String = "Tipada") -> SignalRow {
            SignalRow(key: key, kind: nil, branch: branch, value: .map(fields))
        }
        for unitSymbol in ["PERCENT", "percent", " Percent ", "%"] {
            let f = row(["value": .int(0), "unit": .string(unitSymbol), "metadata": .map(["status": .int(0)])])
            XCTAssertEqual(f.summary, "0 %")
            XCTAssertEqual(f.percentage, 0)
        }
        let decimal = row(["doubleValue": .decimal(0.5), "ratioUnit": .int(1)], branch: "VEP")
        XCTAssertEqual(decimal.summary, "0,5 %")
        XCTAssertEqual(decimal.percentage, 0.5)
        XCTAssertEqual(row(["value": .int(70), "unit": .int(1)]).summary, "70 %")
        XCTAssertEqual(row(["value": .int(70), "unit": .int(1)], key: "odo").summary, "70 km")
        XCTAssertEqual(row(["int_value": .int(12), "pressure_unit": .int(3), "status": .int(0)], branch: "VEP").summary, "12 psi")
        XCTAssertEqual(row(["value": .int(12), "unit": .string("percent"), "status": .string("INVALID")]).summary, "Lectura inválida")
        XCTAssertEqual(row(["value": .int(7), "unit": .string("mW")]).summary, "7 mW")
        XCTAssertEqual(row(["string_value": .string("30 %"), "ratio_unit": .string("PERCENT")], branch: "VEP").summary, "30 %")
        XCTAssertEqual(row(["display_value": .string("30"), "ratio_unit": .string("PERCENT")], branch: "VEP").summary, "30 %")
        XCTAssertNil(row(["value": .int(12), "unit": .string("UNSPECIFIED_RATIO_UNIT")]).percentage)
        XCTAssertNil(row(["int_value": .int(7), "ratio_unit": .int(1), "distance_unit": .int(2)], branch: "VEP").reading?.unit)
        for (entry, symbol) in [("km_per_kwh", "km/kWh"), ("KWH_PER_100KM", "kWh/100 km"),
                                 ("KG_PER_100KM", "kg/100 km"), ("MPG_UK", "mpg (imp.)"), ("MPG_US", "mpg (EE. UU.)")] {
            XCTAssertEqual(Consumption.Branch(unit: entry, individual: nil, group: nil).unitSymbol, symbol)
        }
    }

    func testDurationsFromLargestUnitToSeconds() {
        XCTAssertEqual(DurationUnit.seconds.text(0), "0 s")
        XCTAssertEqual(DurationUnit.seconds.text(1), "1 s")
        XCTAssertEqual(DurationUnit.seconds.text(3_601), "1 h, 0 m, 1 s")
        XCTAssertEqual(DurationUnit.weeks.text(1), "1 semana, 0 d, 0 h, 0 m, 0 s")
        XCTAssertEqual(DurationUnit.days.text(9.5), "1 semana, 2 d, 12 h, 0 m, 0 s")
        XCTAssertEqual(DurationUnit.days.text(29), "4 semanas, 1 d, 0 h, 0 m, 0 s")
        XCTAssertEqual(DurationUnit.days.text(30), "1 mes, 0 semanas, 0 d, 0 h, 0 m, 0 s")
        XCTAssertEqual(DurationUnit.seconds.text(34_218_061), "1 año, 1 mes, 0 semanas, 1 d, 1 h, 1 m, 1 s")
        XCTAssertEqual(DurationUnit.days.text(-31), "−1 mes, 0 semanas, 1 d, 0 h, 0 m, 0 s")
        XCTAssertEqual(DurationUnit.months.text(12), "1 año, 0 meses, 0 semanas, 0 d, 0 h, 0 m, 0 s")
        XCTAssertEqual(DurationUnit.milliseconds.text(59_600), "1 m, 0 s")
        XCTAssertNil(DurationUnit.days.text(.greatestFiniteMagnitude))
        XCTAssertNil(DurationUnit.seconds.text(.nan))
    }

    func testTypedAndVEPDurationsAndClockTimes() {
        func row(_ key: String, _ value: JSONValue, branch: String = "Tipada") -> SignalRow {
            .init(key: key, kind: branch == "VEP" ? "VehicleAttributeStatus" : Schema.catalog[key],
                  branch: branch, value: value)
        }
        let minutes = JSONValue.map(["value": .int(61), "display_value": .string("61")])
        for key in ["driven_time_start", "driven_time_reset", "driven_time_z_e_start", "driven_time_z_e_reset",
                    "auxheatruntime", "precond_duration", "hv_battery_precond_duration", "turn_off_engine_pre_warning_time"] {
            XCTAssertEqual(row(key, minutes).summary, "1 h, 1 m, 0 s", key)
        }
        XCTAssertEqual(Reading(.int(20), key: "duration_after_runtime").text, "20 m, 0 s")
        XCTAssertEqual(row("serviceIntervalDays", .int(1), branch: "VEP").summary, "1 d, 0 h, 0 m, 0 s")
        XCTAssertEqual(row("serviceIntervalDays", .int(-45), branch: "VEP").summary, "−1 mes, 2 semanas, 1 d, 0 h, 0 m, 0 s")
        XCTAssertEqual(row("drivenTimeZEStart", .map(["stringValue": .string("1,5")]), branch: "VEP").summary,
                       "1 m, 30 s")
        XCTAssertEqual(row("driven_time_start", .map(["value": .int(61), "unit": .string("s")])).summary,
                       "1 m, 1 s")
        let updated = row("nueva", .map(["doubleValue": .decimal(1.5), "unit": .string("hours")]), branch: "VEP")
        XCTAssertEqual(updated.summary, "1 h, 30 m, 0 s")
        XCTAssertEqual(updated.reading?.magnitude, 1.5)
        XCTAssertEqual(updated.reading?.unit, "hours")
        XCTAssertEqual(row("nueva", .map(["displayValue": .string("75"), "unit": .string("s")])).summary,
                       "1 m, 15 s")
        let zero = row("driven_time_reset", .int(0))
        XCTAssertTrue(zero.received)
        XCTAssertEqual(zero.summary, "0 s")
        let missing = row("driven_time_reset", .map(["value": .int(0), "status": .string("NOT_AVAILABLE")]))
        XCTAssertFalse(missing.received)
        XCTAssertEqual(missing.summary, "No disponible")
        XCTAssertEqual(row("nueva", .map(["value": .int(61), "unit": .string("km/h")])).summary, "61 km/h")
        XCTAssertEqual(row("duracionDesconocida", .int(61)).summary, "61")
        XCTAssertEqual(row("soh_charge_time_extension", .map(["value": .int(90), "display_value": .string("90 min")])).summary,
                       "1 h, 30 m, 0 s")
        XCTAssertEqual(row("nueva", .map(["stringValue": .string("61 s")]), branch: "VEP").summary, "1 m, 1 s")
        XCTAssertEqual(row("departuretime", .map(["value": .int(480), "unit": .string("T24H"),
                                                  "display_value": .string("08:00")])).summary, "08:00:00")
        for key in ["timestamp", "tire_press_meas_timestamp", "vtime", "evRangeAssistDriveOnTime", "endofchargetime"] {
            XCTAssertNil(row(key, .map(["value": .int(480), "unit": .string("seconds")])).reading?.durationUnit, key)
        }
    }

    func testTimestampsAndVehicleLocalTime() throws {
        let madrid = try XCTUnwrap(TimeZone(identifier: "Europe/Madrid"))
        let winter = JSONValue.int(1_797_062_645), summer = JSONValue.int(1_783_843_445)
        let pressure = try XCTUnwrap(TelemetryTime(key: "tirePressMeasTimestamp"))
        XCTAssertEqual(pressure.text(winter, zone: madrid), "09:04:05")
        XCTAssertEqual(pressure.text(summer, zone: madrid), "10:04:05")
        XCTAssertEqual(TelemetryTime(key: "vtime")?.text(winter, zone: madrid), "08:04:05")
        let proto = JSONValue.map(["seconds": .string("1797062645"), "nanos": .int(999_999_999)])
        XCTAssertEqual(TelemetryTime(key: "predicted_end_time", kind: "Timestamp")?.text(proto, zone: madrid), "09:04:05")
        XCTAssertEqual(TelemetryTime(key: "timestamp_in_ms")?.text(.int(3_661_999), zone: .gmt), "01:01:01")
        XCTAssertEqual(TelemetryTime(key: "tripTimestamp")?.text(.int(1_797_062_645_123), zone: madrid), "09:04:05")
        XCTAssertEqual(pressure.text(.string("2026-12-12T10:04:05.123+02:00"), zone: madrid), "09:04:05")
        XCTAssertEqual(TelemetryTime.isoTime(.string("2026-07-12T08:04:05Z"), zone: madrid), "10:04:05")
        XCTAssertNil(pressure.text(.int(Int64.max)))
        XCTAssertNil(TelemetryTime(key: "last_park_event_id"))
        XCTAssertNil(TelemetryTime(key: "departuretimesoc"))
    }

    func testTimesOnTypedAndVEPCards() {
        func row(_ key: String, _ value: JSONValue, _ branch: String = "Tipada") -> SignalRow {
            .init(key: key, kind: branch == "VEP" ? "VehicleAttributeStatus" : Schema.catalog[key], branch: branch, value: value)
        }
        XCTAssertEqual(row("vtime", .map(["value": .int(1_797_062_645)])).summary, "08:04:05")
        XCTAssertEqual(row("vTime", .map(["stringValue": .string("1797062645")]), "VEP").summary, "08:04:05")
        let iso = JSONValue.string("2026-07-12T08:04:05Z")
        XCTAssertEqual(row("ultimoContacto", iso, "VEP").summary, TelemetryTime.isoTime(iso))
        let note = "2026-07-12T08:04:05Z revisión pendiente"
        XCTAssertEqual(row("nota", .string(note)).summary, note)
        XCTAssertEqual(row("auxheattime1", .int(0)).summary, "00:00:00")
        XCTAssertEqual(row("endofchargetime", .int(1439)).summary, "23:59:00")
        XCTAssertEqual(row("departuretime", .map(["displayValue": .string("6:03 PM")]), "VEP").summary, "18:03:00")
        XCTAssertEqual(row("nextDepartureTime", .map(["nextDepartureTimeValue": .map(["hour": .int(7), "minute": .int(4)])]), "VEP").summary, "07:04:00")
        XCTAssertEqual(row("next_departure_time", .map(["value": .map([:])])).summary, "00:00:00")
        XCTAssertEqual(row("vtime", .map(["value": .int(0), "status": .string("INVALID")])).summary, "Lectura inválida")
        XCTAssertNil(row("last_park_event", .map(["metadata": .map(["timestamp": .map(["seconds": .int(5)])])])).timeText)
        XCTAssertNil(row("endofchargetime", .int(1440)).timeText)
        XCTAssertEqual(row("contador", .int(1_797_062_645)).summary, "1797062645")
    }

    @MainActor func testTelemetrySeriesByVehicleAndBranch() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let store = GarageStore(directory: dir, defaults: defaults)
        let file = try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json"))
        try store.importSnapshot(file)
        func send(_ n: Int64, _ data: [String: JSONValue], branch: StatusEvent.Branch = .typed,
                  vehicle: String = "DEMO-G", full: Bool = false) {
            store.receive(.init(branch: branch, sequence: n, changes: [
                .init(identifier: vehicle, full: full, readings: data)
            ]))
        }
        func points(_ branch: StatusEvent.Branch = .typed, _ id: String = "DEMO-G") -> [Double] {
            store.series(vehicle: id, branch: branch, key: "nueva").map(\.value)
        }
        send(1, ["nueva": .int(0)])
        send(1, ["nueva": .int(99)])
        send(2, ["otra": .bool(true)])
        XCTAssertEqual(points(), [0])
        send(1, ["nueva": .int(8)], branch: .vep)
        send(3, ["nueva": .int(42)], vehicle: "DEMO-EQE")
        for n in 4...126 { send(Int64(n), ["nueva": .int(Int64(n))]) }
        XCTAssertEqual(points().count, 120)
        XCTAssertEqual(points().first, 7)
        send(127, ["nueva": .map(["value": .int(3), "unit": .string("MILES"), "status": .string("VALUE_SET")])])
        XCTAssertEqual(points(), [3])
        send(128, ["nueva": .map(["value": .int(4), "unit": .string("mi"), "status": .string("VALUE_SET")])])
        XCTAssertEqual(points(), [3, 4])
        send(129, ["nueva": .map(["value": .int(7), "unit": .string("KILOMETERS"), "status": .string("VALUE_SET")])])
        XCTAssertEqual(points(), [7])
        send(130, ["nueva": .map(["value": .int(0), "status": .string("INVALID")])])
        XCTAssertTrue(points().isEmpty)
        send(131, ["nueva": .int(0)])
        send(132, [:], full: true)
        XCTAssertTrue(points().isEmpty)
        XCTAssertEqual(points(.vep), [8])
        XCTAssertEqual(points(.typed, "DEMO-EQE"), [42])
        try store.importSnapshot(file)
        XCTAssertTrue(points(.vep).isEmpty)
        XCTAssertTrue(points(.typed, "DEMO-EQE").isEmpty)
    }

    @MainActor func testWebSocketHandshakeFailureClosesChannel() async throws {
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: "wss://127.0.0.1:1",
                                 token: "prueba", country: "es")
        let options = URLSessionConfiguration.ephemeral
        options.timeoutIntervalForResource = 3
        let log = RequestLog()
        let service = MercedesService(cfg, session: URLSession(configuration: options), log: log)
        defer { service.close() }
        var disconnected = false
        do {
            try await service.listen(channel: { send in
                XCTAssertNil(send)
                disconnected = send == nil
            }, pendingItems: { Data() }, result: { _ in XCTFail("Received a command while offline") },
               receive: { _ in XCTFail("Received telemetry while offline") })
            XCTFail("Expected the handshake to fail")
        } catch {
            XCTAssertTrue(disconnected)
            let call = try XCTUnwrap(log.calls.last)
            XCTAssertEqual(call.operation, .channel)
            XCTAssertNotEqual(call.status, "En curso")
        }
    }

    func testWebSocketHandshakeHeaders() async throws {
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "", events: "wss://canal.invalid/v2/ws",
                                 token: "prueba", country: "es")
        let service = MercedesService(cfg, locale: Locale(identifier: "zh-Hant-TW-u-ca-chinese"))
        defer { service.close() }
        let url = try XCTUnwrap(cfg.events)
        let opening = try await service.serviceRequest(url)
        XCTAssertEqual(opening.value(forHTTPHeaderField: "Authorization"), "prueba")
        XCTAssertEqual(opening.value(forHTTPHeaderField: "APP-SESSION-ID"), cfg.sessionID.uuidString)
        XCTAssertEqual(opening.value(forHTTPHeaderField: "OUTPUT-FORMAT"), "PROTO")
        XCTAssertEqual(opening.value(forHTTPHeaderField: "X-SessionId"), cfg.sessionID.uuidString)
        XCTAssertNotNil(opening.value(forHTTPHeaderField: "X-TrackingId").flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(opening.value(forHTTPHeaderField: "X-Locale"), "zh-TW")
        let app = AppIdentifiers()
        XCTAssertEqual(opening.value(forHTTPHeaderField: "X-ApplicationName"), app.name)
        XCTAssertEqual(opening.value(forHTTPHeaderField: "ris-application-version"), app.version)
    }

    func testRESTWithLocalTransport() async throws {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockHTTP.self]
        let session = URLSession(configuration: options)
        let cfg = try Connection(base: "https://garaje.invalid", consumption: "https://lecturas.invalid", events: nil, token: "prueba", country: "es")
        let log = RequestLog()
        let service = MercedesService(cfg, session: session, log: log, locale: Locale(identifier: "en-US-u-rg-eszzzz"))
        defer { service.close() }
        let g = try await service.garage { diagnostics in
            XCTAssertEqual(diagnostics.httpStatus, 200)
            XCTAssertNil(diagnostics.details418)
            XCTAssertTrue(diagnostics.identifiers.isEmpty)
        }
        XCTAssertEqual(g.vehicles.map(\.id), ["V1"])
        let c = try await service.consumption("V1")
        XCTAssertEqual(c.electric?.individual?.avg, 16.8)
        do { _ = try await service.consumption("V2"); XCTFail("Expected an access error") }
        catch AppError.http(403) { }
        do { _ = try await service.consumption("SINRED"); XCTFail("Expected a transport error") }
        catch let error as URLError { XCTAssertEqual(error.code, .timedOut) }
        let calls = await log.calls
        XCTAssertEqual(calls.map(\.operation), [.garage, .consumption, .consumption, .consumption])
        XCTAssertEqual(calls.map(\.httpCode), [200, 200, 403, nil])
        XCTAssertNil(calls[0].status)
        XCTAssertEqual(calls[2].status, AppError.http(403).localizedDescription)
        for call in calls {
            XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-Locale"), "en-US")
            XCTAssertEqual(call.request.value(forHTTPHeaderField: "X-SessionId"), cfg.sessionID.uuidString)
            XCTAssertNil(call.request.value(forHTTPHeaderField: "APP-SESSION-ID"))
            XCTAssertNil(call.request.value(forHTTPHeaderField: "OUTPUT-FORMAT"))
        }
        let trackingIDs = calls.compactMap { $0.request.value(forHTTPHeaderField: "X-TrackingId").flatMap(UUID.init(uuidString:)) }
        XCTAssertEqual(Set(trackingIDs).count, calls.count)
        XCTAssertTrue(calls[0].curl.contains("'X-Locale: en-US'"))
        XCTAssertFalse(calls[0].curl.contains("eszzzz"))
        XCTAssertTrue(calls[2].curl.contains("V2/consumption?countryCode=ES"))
        XCTAssertTrue(calls[3].curl.contains("SINRED/consumption?countryCode=ES"))
        XCTAssertEqual(calls[3].status, URLError(.timedOut).localizedDescription)
        XCTAssertThrowsError(try Connection(base: "http://garaje.invalid", consumption: "", events: nil, token: "x", country: "es"))
    }

    @MainActor func testConsumptionHTTP412Log() async throws {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockHTTP.self]
        let cfg = try Connection(base: "https://lecturas.invalid", consumption: "", events: nil, token: "prueba", country: "es")
        let log = RequestLog()
        let service = MercedesService(cfg, session: URLSession(configuration: options), log: log)
        defer { service.close() }
        do {
            _ = try await service.consumption("DEMO-FIN")
            XCTFail("Expected HTTP 412")
        } catch AppError.http(412) {}
        let call = try XCTUnwrap(log.calls.last)
        XCTAssertEqual(call.httpCode, 412)
        let detail = try XCTUnwrap(call.consumptionDetails)
        XCTAssertEqual(detail.code, "SERVICE_INACTIVE")
        XCTAssertTrue(detail.text.contains("Servicio inactivo"))
        for secret in ["DEMO-FIN", "prueba", "WDD12345678901234", "otra-credencial", "secreto-refresco", "eco-sensible", "dato-interno"] {
            XCTAssertFalse((detail.text + call.displayPath).contains(secret))
        }
    }

    func testConsumptionErrorFormats() throws {
        let url = try XCTUnwrap(URL(string: "https://lecturas.invalid/v3/vehicle/DEMO/consumption"))
        func detail(_ bodyData: String, kind: String) throws -> ConsumptionDetails {
            let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 412, httpVersion: nil,
                                                     headerFields: ["Content-Type": kind]))
            return ConsumptionDetails(data: Data(bodyData.utf8), response: http, request: URLRequest(url: url))
        }
        let numeric = try detail(#"{"errors":[{"errorCode":702,"errorMessage":"Servicio pendiente"}]}"#, kind: "application/json")
        XCTAssertEqual(numeric.code, "702")
        XCTAssertEqual(numeric.message, "Servicio pendiente")
        XCTAssertEqual(try detail("Service inactive", kind: "text/plain").message, "Service inactive")
        for (bodyData, kind) in [("", "application/json"), ("{\"token\":", "text/plain"), ("<p>DEMO</p>", "text/html")] {
            XCTAssertEqual(try detail(bodyData, kind: kind).text, "Sin detalle de Mercedes")
        }
    }

    @MainActor func testGarageEmptyBadRequestPreservesStatusWithoutRetry() async throws {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockHTTP.self]
        let cfg = try Connection(base: "https://bad-request.invalid", consumption: "", events: nil,
                                 country: "FR", sessionID: UUID(), refreshAfterRejection: { _ in
            XCTFail("HTTP 400 must not refresh credentials")
            return "prueba"
        }, access: { "prueba" })
        let log = RequestLog()
        let service = MercedesService(cfg, session: URLSession(configuration: options), log: log, locale: Locale(identifier: "fr"))
        defer { service.close() }
        do {
            _ = try await service.garage { diagnostics in
                XCTAssertEqual(diagnostics.httpStatus, 400)
                XCTAssertNil(diagnostics.details418)
            }
            XCTFail("Expected HTTP 400")
        } catch AppError.http(400) {}
        XCTAssertEqual(log.calls.map(\.httpCode), [400])
    }

    @MainActor func testGarageRejectionDiagnostics() async throws {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [MockHTTP.self]
        let cfg = try Connection(base: "https://rechazo.invalid", consumption: "", events: nil, token: "prueba", country: "es")
        let log = RequestLog()
        let service = MercedesService(cfg, session: URLSession(configuration: options), log: log, locale: Locale(identifier: "es_ES"))
        defer { service.close() }
        let start = Date()
        var receivedValue: GarageDiagnostics?
        do {
            _ = try await service.garage { receivedValue = $0 }
            XCTFail("Expected HTTP 418")
        } catch AppError.http(418) {}
        let query = try XCTUnwrap(receivedValue)
        let call = try XCTUnwrap(log.calls.first)
        XCTAssertEqual(call.httpCode, 418)
        XCTAssertNil(call.status)
        let app = AppIdentifiers()
        for value in ["--request 'GET'", "'https://rechazo.invalid/v2/vehicles'", "Bearer prueba", query.trackingID,
                      "application/json", app.name, app.version, "X-Locale: es-ES"] {
            XCTAssertTrue(call.curl.contains(value))
        }
        XCTAssertTrue((start...Date()).contains(query.time))
        XCTAssertEqual(query.httpStatus, 418)
        XCTAssertNotNil(UUID(uuidString: query.trackingID))
        XCTAssertEqual(query.identifiers, ["X-Request-ID": "ABCDEF0123456789", "X-TrackingId": query.trackingID])
        let detail = try XCTUnwrap(query.details418)
        XCTAssertTrue(detail.headers.lowercased().contains("set-cookie: [oculto]"))
        XCTAssertTrue(detail.headers.lowercased().contains("content-type: application/json"))
        XCTAssertTrue(detail.bodyData.contains("Access denied"))
        for sensitive in ["solo-de-prueba", "persona@example.invalid", "WDD12345678901234", "secreto-anidado"] {
            XCTAssertFalse((detail.headers + detail.bodyData).contains(sensitive))
        }
    }

    func testResponse418DetailsForHTMLEmptyAndBinaryBodies() throws {
        let response = try XCTUnwrap(HTTPURLResponse(url: URL(fileURLWithPath: "/"), statusCode: 418,
                                                     httpVersion: nil, headerFields: nil))
        func bodyData(_ data: Data) -> String {
            Response418(http: response, data: data, identifiers: [:], credential: nil).bodyData
        }
        let html = "<html><script>hiddenData()</script><p>Request blocked for persona@example.invalid</p></html>"
        XCTAssertEqual(bodyData(Data(html.utf8)), "Request blocked for [oculto]")
        XCTAssertEqual(bodyData(Data()), "Vacío")
        XCTAssertTrue(bodyData(Data([0xff])).contains("binario"))
        XCTAssertTrue(bodyData(Data(repeating: 65, count: 65537)).contains("omitido"))
        XCTAssertEqual(Response418.sanitizedID("ABCDEF0123456789", credential: "ABCDEF0123456789"), "[oculto]")
    }
}

final class MockHTTP: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(request.httpMethod, "GET")
        let app = AppIdentifiers()
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), app.defaultUserAgent)
        XCTAssertEqual(request.value(forHTTPHeaderField: "ris-os-name"), app.system)
        XCTAssertEqual(request.value(forHTTPHeaderField: "ris-os-version"), app.systemVersion)
        XCTAssertEqual(request.value(forHTTPHeaderField: "ris-sdk-version"), app.sdk)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer prueba")
        var status = 200
        var headers: [String: String] = [:]
        let raw: String
        switch (url.host, url.path) {
        case ("garaje.invalid", "/v2/vehicles"):
            XCTAssertNil(url.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-ApplicationName"), app.name)
            XCTAssertEqual(request.value(forHTTPHeaderField: "ris-application-version"), app.version)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Locale")?.split(separator: "-").count, 2)
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-TrackingId").flatMap(UUID.init(uuidString:)))
            raw = #"{"assignedVehicles":[{"vin":"V1"}],"fleets":[{"bookedVehicles":[{"vin":"V1","licensePlate":"1234 DEM"}]}]}"#
        case ("seleccion.invalid", "/v2/vehicles"):
            raw = #"{"assignedVehicles":[{"vin":"V1"},{"vin":"V2","fin":"F2"}]}"#
        case ("atributos.invalid", "/v1/vehicle/V2/vehicleattributes"):
            XCTAssertNil(url.query)
            let metadata = CommandProtobuf.block(1, CommandProtobuf.integer(1, 123)) + CommandProtobuf.integer(2, 0)
            let battery = CommandProtobuf.integer(1, 0) + CommandProtobuf.block(2, metadata)
            let data = CommandProtobuf.block(1, Data("F2".utf8)) + CommandProtobuf.block(196, battery)
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        case ("seleccion.invalid", "/parcial/v2/vehicles"):
            raw = #"{"assignedVehicles":[{"vin":"V3"},{"vin":"V1"},{"fin":"F2"}]}"#
        case ("bad-request.invalid", "/v2/vehicles"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Locale"), "fr-FR")
            status = 400
            headers = ["Content-Type": "application/json", "Content-Length": "0"]
            raw = ""
        case ("rechazo.invalid", "/v2/vehicles"):
            status = 418
            headers = ["x-request-id": "ABCDEF0123456789", "Set-Cookie": "solo-de-prueba",
                       "Content-Type": "application/json", "X-Account": "persona@example.invalid"]
            headers["x-trackingid"] = request.value(forHTTPHeaderField: "X-TrackingId")
            raw = #"{"status":418,"message":"Access denied for persona@example.invalid","vin":"WDD12345678901234","errors":[{"access_token":"secreto-anidado"}]}"#
        case ("lecturas.invalid","/v3/vehicle/DEMO-FIN/consumption"):
            status = 412
            headers = ["Content-Type": "application/json"]
            raw = #"{"error":{"code":"SERVICE_INACTIVE","message":"Servicio inactivo DEMO-FIN WDD12345678901234 prueba Bearer otra-credencial refresh_token=secreto-refresco eco-sensible","extra":"dato-interno"},"info":{"access_token":"eco-sensible"}}"#
        case ("lecturas.invalid","/v3/vehicle/SINRED/consumption"):
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        case ("lecturas.invalid","/v3/vehicle/V1/consumption"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-ApplicationName"), app.name)
            XCTAssertEqual(request.value(forHTTPHeaderField: "ris-application-version"), app.version)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Locale")?.split(separator: "-").count, 2)
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-TrackingId").flatMap(UUID.init(uuidString:)))
            XCTAssertEqual(url.query, "countryCode=ES")
            raw = #"{"electric":{"unit":"kWh/100km","individual":{"avg":16.8}}}"#
        default: status = 403; raw = "{}"
        }
        let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(raw.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension Bundle {
    /// Test fixtures such as Sample Garage.json: the Xcode test bundle,
    /// or SwiftPM's resource bundle in Package.swift builds.
    static var fixtures: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        Bundle(for: GarageTests.self)
        #endif
    }
}
