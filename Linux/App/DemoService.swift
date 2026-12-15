#if os(Linux)
import CAdwaita
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A simulated Mercedes me connection for MERCHE_DEMO=1, so the Controls page and other
/// live-only screens can be tried and screenshotted without an account, like the simulated
/// connection behind the macOS README screenshots.
///
/// Two accounts share the EQE, as in the README: "Personal" lists the G-Class and the EQE,
/// "Trabajo" the C-Class and the EQE. A URLProtocol serves the REST requests (vehicles,
/// consumption, command capabilities and software updates). Telemetry arrives through
/// GarageStore.receive, as the live channel delivers it, and a simulated channel confirms
/// commands step by step. Nothing leaves this computer.
@MainActor
enum DemoService {
    nonisolated static var isEnabled: Bool { ProcessInfo.processInfo.environment["MERCHE_DEMO"] != nil }

    /// Whether the window uses the simulated store.
    static var isActive: Bool { store != nil }

    private static var store: GarageStore?
    private static var suite: String?
    private static var directory: URL?
    private static var regularLanguage: LanguagePreferences?
    private static var observation: ObservationToken?

    /// With MERCHE_DEMO, a GarageStore whose services use the simulated transport; otherwise nil.
    /// It also keeps sessions in memory, so the demo never reaches the user's keyring.
    static func makeStore(enabled: Bool = isEnabled) -> GarageStore? {
        guard enabled else { return nil }
        MercedesKeychain.useMemoryStorage()
        // Keep the demo's snapshots, history and preferences apart from the user's data.
        let directory = FileManager.default.temporaryDirectory.appending(path: "merche-demo-" + UUID().uuidString)
        let suite = "com.merche.demo." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let images = directory.appending(path: "Imagenes")
        let store = GarageStore(directory: directory, defaults: defaults) { connection, log in
            MercedesService(connection, session: session(), log: log, imageDirectory: images)
        }
        Self.store = store
        Self.suite = suite
        Self.directory = directory
        // Settings and the language picker write to the demo's preferences, not the user's.
        regularLanguage = LanguagePreferences.shared
        LanguagePreferences.shared = LanguagePreferences(defaults: defaults)
        return store
    }

    /// The simulated transport. It answers every request, so nothing reaches Mercedes me.
    static func session() -> URLSession {
        let options = URLSessionConfiguration.ephemeral
        options.protocolClasses = [DemoTransport.self]
        options.httpShouldSetCookies = false
        return URLSession(configuration: options)
    }

    /// Removes the demo's files and preferences when the app quits.
    static func finish() {
        guard let store else { return }
        if let suite { store.defaults.removePersistentDomain(forName: suite) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
        if let regularLanguage { LanguagePreferences.shared = regularLanguage }
        regularLanguage = nil
        Self.store = nil
    }

    /// Connects the simulated accounts after the window appears.
    static func start(main: MainWindow) {
        guard let store else { return }
        observation = store.objectWillChange.observe {
            MainActor.assumeIsolated { onIdle { attachChannel() } }
        }
        // The vehicles arrive after launch, so choose MERCHE_VEHICLE as the remembered vehicle,
        // which the store selects when the accounts connect. Selecting it afterwards would cancel
        // the first vehicle's downloads as they complete, which can deadlock Linux Foundation.
        if let wanted = ProcessInfo.processInfo.environment["MERCHE_VEHICLE"],
           let vin = DemoData.vehicles.keys.first(where: { $0 == wanted || DemoData.plate($0) == wanted }) {
            store.defaults.set([vin], forKey: "ultimoVehiculoSeleccionado")
        }
        Task { @MainActor in
            if let failure = await connectAccounts() { main.toast(failure) }
            await demonstrate(main: main)
        }
    }

    /// Connects the simulated accounts and sends their readings. Returns the first error.
    @discardableResult
    static func connectAccounts() async -> String? {
        guard let store else { return nil }
        var failure: String?
        for account in DemoData.accounts {
            do {
                let connection = try Connection(base: "https://\(account.id).demo.invalid", consumption: "", events: nil,
                                                country: "ES", sessionID: UUID(), access: { "demo" })
                try await store.connect(connection, account: account.id)
                store.renameAccount(account.id, name: account.name)
                for vin in account.vehicles {
                    guard let readings = DemoData.readings(vin) else { continue }
                    let change = StatusChange(identifier: vin, full: true, readings: readings)
                    store.receive(StatusEvent(branch: .typed, sequence: nil, changes: [change]), account: account.id)
                }
                if let vep = DemoData.vep(account.vehicles) {
                    store.receive(StatusEvent(branch: .vep, sequence: nil, changes: vep), account: account.id)
                }
            } catch {
                failure = failure ?? error.localizedDescription
            }
        }
        if store.selected == nil { store.selected = store.garage.vehicles.first?.id }
        attachChannel()
        return failure
    }

    /// Closes an imported snapshot and returns to the simulated garage instead of
    /// restoring real accounts.
    static func closeFile(access: MercedesSignIn) async {
        guard let store, case .file = store.source else { return }
        access.closeFile(in: store)
        await connectAccounts()
    }

    /// Developer checks: MERCHE_DEMO_FORM=<command> opens that command's form and
    /// MERCHE_DEMO_SEND=<command> sends it with default values, to see the progress.
    private static func demonstrate(main: MainWindow) async {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment["MERCHE_DEMO_FORM"] ?? environment["MERCHE_DEMO_SEND"], let store,
              let control = CommandDefinition.all.first(where: { $0.id == id }) else { return }
        for _ in 0..<50 where store.controls.availableCommands[id] == nil || !store.controls.connected {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let vehicle = store.vehicle, let capability = store.controls.availableCommands[id] else { return }
        if environment["MERCHE_DEMO_SEND"] != nil {
            let pin = CommandContract.contracts[id]?.requiresPIN == true ? "1234" : nil
            await store.controls.send(control, capability: capability, rows: [[:]], vehicle: vehicle.id,
                                      revision: store.controls.revision, pin: pin)
        } else {
            main.controls.open(control, capability: capability, vehicle: vehicle, compact: false)
        }
    }

    /// The live channel is a WebSocket, which a URLProtocol can't serve. Give the selected
    /// account's controls a simulated channel instead whenever they have none.
    private static func attachChannel() {
        guard let store, store.selectedAccount?.isConnected == true else { return }
        let controls = store.controls
        guard !controls.connected else { return }
        controls.channel { [weak controls] _ in
            guard let controls else { return }
            simulate(controls)
        }
    }

    /// Reports the steps of a sent command as Mercedes me would: received by the service,
    /// the PIN validated when the command needs one, then confirmed by the vehicle.
    private static func simulate(_ controls: VehicleControls) {
        guard let (vehicle, activity) = controls.activity.first(where: { $0.value.pending && $0.value.status == .sending })
        else { return }
        let pin = CommandContract.contracts[activity.control.id]?.requiresPIN == true
        let steps: [(Double, UInt64)] = pin ? [(0.6, 1), (1.6, 8), (3.4, 5)] : [(0.6, 1), (3.0, 5)]
        for (delay, status) in steps {
            Task { @MainActor [weak controls] in
                try? await Task.sleep(for: .seconds(delay))
                controls?.receive(CommandResult(vehicle: vehicle, request: activity.request, status: status,
                                                timestamp: UInt64(Date().timeIntervalSince1970 * 1000)), vehicle: vehicle)
            }
        }
    }
}

/// The simulated accounts, vehicles and readings.
private enum DemoData {
    struct Account {
        let id: String
        let name: String
        let vehicles: [String]
    }

    static let accounts = [
        Account(id: "demo-personal", name: "Personal", vehicles: ["DEMO-G", "DEMO-EQE"]),
        Account(id: "demo-trabajo", name: "Trabajo", vehicles: ["DEMO-C", "DEMO-EQE"]),
    ]

    static let vehicles: [String: String] = [
        "DEMO-G": #"{"vin":"DEMO-G","carline":"Mercedes-AMG G 63","licensePlate":"G · DEMO","isOwner":true,"salesRelatedInformation":{"baumuster":{"baumusterDescription":"Mercedes-AMG G 63","baumuster":"4632761"},"paint":{"description":"Blanco polar"},"upholstery":{"description":"Cuero nappa negro"}}}"#,
        "DEMO-EQE": #"{"vin":"DEMO-EQE","carline":"EQE 350+","licensePlate":"EQ · DEMO","isOwner":true,"salesRelatedInformation":{"baumuster":{"baumusterDescription":"EQE 350+","baumuster":"029501"},"line":{"description":"AMG Line"},"paint":{"description":"Plata high-tech"},"upholstery":{"description":"Cuero negro"}}}"#,
        "DEMO-C": #"{"vin":"DEMO-C","carline":"C 300 e","licensePlate":"C · DEMO","isOwner":false,"salesRelatedInformation":{"baumuster":{"baumusterDescription":"C 300 e","baumuster":"2060541"},"line":{"description":"Avantgarde"},"paint":{"description":"Gris grafito"},"upholstery":{"description":"Símil cuero negro"}}}"#,
    ]

    static func plate(_ vin: String) -> String? {
        vehicles[vin].flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8)) }?["licensePlate"]?.text
    }

    static func garage(_ account: String) -> String? {
        guard let account = accounts.first(where: { $0.id == account }) else { return nil }
        return #"{"assignedVehicles":["# + account.vehicles.compactMap { vehicles[$0] }.joined(separator: ",") + "]}"
    }

    static let consumption: [String: String] = [
        "DEMO-G": #"{"liquid":{"unit":"l/100km","individual":{"avg":11.4,"consumptionType":"SINCE_RESET"},"group":{"avg":12.1,"min":9.2,"max":14.6}}}"#,
        "DEMO-EQE": #"{"electric":{"unit":"kWh/100km","individual":{"avg":16.8,"consumptionType":"SINCE_RESET"},"group":{"min":12.1,"avg":17.2,"max":22.6}}}"#,
        "DEMO-C": #"{"liquid":{"unit":"l/100km","individual":{"avg":2.1,"consumptionType":"SINCE_RESET"},"group":{"avg":2.6,"min":1.2,"max":5.8}},"electric":{"unit":"kWh/100km","individual":{"avg":19.4,"consumptionType":"SINCE_RESET"},"group":{"min":15.9,"avg":20.3,"max":25.1}}}"#,
    ]

    // MARK: Command capabilities

    private static func command(_ name: String, _ parameters: String = "") -> String {
        #"{"commandName":"\#(name)","isAvailable":true"# + (parameters.isEmpty ? "" : #","parameters":[\#(parameters)]"#) + "}"
    }

    private static func parameter(_ name: String, enums: [String]? = nil, bools: String? = nil,
                                  min: Double? = nil, max: Double? = nil, steps: Double? = nil) -> String {
        var fields = [#""parameterName":"\#(name)""#]
        if let enums { fields.append(#""allowedEnums":["# + enums.map { #""\#($0)""# }.joined(separator: ",") + "]") }
        if let bools { fields.append(#""allowedBools":"\#(bools)""#) }
        if let min { fields.append(#""minValue":\#(min)"#) }
        if let max { fields.append(#""maxValue":\#(max)"#) }
        if let steps { fields.append(#""steps":\#(steps)"#) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    private static var shared: [String] {
        let doors = parameter("DOORS", enums: ["FRONT_LEFT", "FRONT_RIGHT", "REAR_LEFT", "REAR_RIGHT", "TRUNK", "FUEL_FLAP"])
        let windows = ["WINDOW_FRONT_LEFT", "WINDOW_FRONT_RIGHT", "WINDOW_REAR_LEFT", "WINDOW_REAR_RIGHT"]
            .map { parameter($0, min: 0, max: 100, steps: 10) }.joined(separator: ",")
        return [
            command("DOORS_LOCK"), command("DOORS_UNLOCK", doors),
            command("WINDOWS_OPEN"), command("WINDOWS_CLOSE"), command("WINDOWS_VENTILATE"), command("WINDOWS_MOVE", windows),
            command("SIGPOS_START", [
                parameter("SIGPOS_TYPE", enums: ["LIGHT_ONLY", "HORN_ONLY", "LIGHT_AND_HORN"]),
                parameter("HORN_REPEAT", min: 1, max: 10), parameter("SIGPOS_DURATION", min: 5, max: 300, steps: 5),
            ].joined(separator: ",")),
            command("SPEEDALERT_START", [parameter("THRESHOLD", min: 30, max: 250, steps: 10), parameter("ALERT_END_TIME")]
                .joined(separator: ",")),
            command("SPEEDALERT_STOP"),
            command("THEFTALARM_START", parameter("ALARM_DURATION_IN_SECONDS", min: 10, max: 300)),
            command("THEFTALARM_STOP"),
            command("THEFTALARM_SELECT_INTERIOR"), command("THEFTALARM_DESELECT_INTERIOR"),
            command("THEFTALARM_SELECT_TOW"), command("THEFTALARM_DESELECT_TOW"),
        ]
    }

    private static func capabilities(_ vin: String) -> String {
        var commands = shared
        let climate = parameter("TYPE", enums: ["NOW", "DEPARTURE"])
        let zones = [parameter("TEMPERATURE_POINTS_ZONE", enums: ["FRONT_LEFT", "FRONT_RIGHT"]),
                     parameter("TEMPERATURE_POINTS_TEMPERATURE", min: 16, max: 28, steps: 0.5)].joined(separator: ",")
        switch vin {
        case "DEMO-EQE":
            commands += [
                command("ZEV_PRECONDITIONING_START", [climate, parameter("DEPARTURE_TIME", min: 0, max: 1439, steps: 15)]
                    .joined(separator: ",")),
                command("ZEV_PRECONDITIONING_STOP", climate),
                command("TEMPERATURE_CONFIGURE", zones),
                command("ZEV_PRECONDITION_CONFIGURE_SEATS", ["FRONT_LEFT_SEAT", "FRONT_RIGHT_SEAT"]
                    .map { parameter($0, bools: "TRUE_AND_FALSE") }.joined(separator: ",")),
                command("BATTERY_MAX_SOC_CONFIGURE", parameter("MAX_SOC", min: 50, max: 100, steps: 10)),
                command("CHARGING_CONFIGURE", [parameter("ACTION", enums: ["START", "PAUSE", "RESUME", "STOP"]),
                                               parameter("TARGET_SOC", min: 50, max: 100, steps: 5)].joined(separator: ",")),
                command("CHARGE_PROGRAM_CONFIGURE", [
                    parameter("CHARGE_PROGRAM", enums: ["DEFAULT_CHARGEPROGRAM", "HOME_CHARGEPROGRAM", "WORK_CHARGEPROGRAM"]),
                    parameter("MAX_SOC", min: 50, max: 100, steps: 10), parameter("AUTO_UNLOCK", bools: "TRUE_AND_FALSE"),
                ].joined(separator: ",")),
                command("CHARGING_CLOCK_TIMER_CONFIGURE", [
                    parameter("CLOCK_TIMER_CONFIGURE_ENTRY_TIMER_ID", min: 1, max: 4),
                    parameter("CLOCK_TIMER_CONFIGURE_ENTRY_ACTION", enums: ["DELETE", "DEACTIVATE", "ACTIVATE"]),
                    parameter("CLOCK_TIMER_CONFIGURE_ENTRY_START_TIME_HOUR", min: 0, max: 23),
                    parameter("CLOCK_TIMER_CONFIGURE_ENTRY_START_TIME_MIN", min: 0, max: 45, steps: 15),
                    parameter("CLOCK_TIMER_CONFIGURE_ENTRY_END_TIME_HOUR", min: 0, max: 23),
                    parameter("CLOCK_TIMER_CONFIGURE_ENTRY_END_TIME_MIN", min: 0, max: 45, steps: 15),
                    parameter("CLOCK_TIMER_CONFIGURE_ENTRY_DAYS", enums: ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY",
                                                                           "SATURDAY", "SUNDAY"]),
                ].joined(separator: ",")),
                command("HVBATTERY_START_CONDITIONING"), command("HVBATTERY_STOP_CONDITIONING"),
                command("SUNROOF_MOVE", [parameter("SUNROOF", min: 0, max: 200, steps: 10),
                                         parameter("SUNROOF_BLIND_FRONT", min: 0, max: 100, steps: 25)].joined(separator: ",")),
                command("REMOTE_UPDATE_START", parameter("PKG_ID")),
            ]
        case "DEMO-G":
            commands += [
                command("AUXHEAT_START"), command("AUXHEAT_STOP"),
                command("AUXHEAT_CONFIGURE", [
                    parameter("TIME_SELECTION", enums: ["NO_SELECTION", "TIME_1", "TIME_2", "TIME_3"]),
                    parameter("PARAM_TIME_1", min: 0, max: 1435, steps: 5), parameter("PARAM_TIME_2", min: 0, max: 1435, steps: 5),
                    parameter("PARAM_TIME_3", min: 0, max: 1435, steps: 5),
                ].joined(separator: ",")),
                command("ENGINE_START"), command("ENGINE_STOP"),
                command("SUNROOF_OPEN"), command("SUNROOF_CLOSE"), command("SUNROOF_LIFT"),
                command("STAGEMODE_START"), command("STAGEMODE_STOP"),
            ]
        default:
            commands += [
                command("ZEV_PRECONDITIONING_START", climate), command("ZEV_PRECONDITIONING_STOP", climate),
                command("TEMPERATURE_CONFIGURE", zones),
                command("BATTERY_CHARGE_PROGRAM_CONFIGURE", parameter("CHARGE_PROGRAM", enums: ["DEFAULT", "INSTANT"])),
                command("WEEK_PROFILE_CONFIGURE", [
                    parameter("WEEKLY_SET_HU_DAY", enums: ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY"]),
                    parameter("WEEKLY_SET_HU_TIME", min: 0, max: 1435, steps: 5),
                ].joined(separator: ",")),
            ]
        }
        return #"{"commands":["# + commands.joined(separator: ",") + "]}"
    }

    static let updates = #"{"updates":[{"title":"Sistema multimedia 2026.12","status":"PENDING","campaignId":"DEMO-2612","remoteUpdateStart":{"packageId":"PKG-DEMO-2612","startable":true}}]}"#

    // MARK: Telemetry

    private static func timestamped(_ value: String, unit: String? = nil, at seconds: Int) -> String {
        let unitField = unit.map { #""unit":"\#($0)","# } ?? ""
        return #"{"value":\#(value),\#(unitField)"metadata":{"timestamp":{"seconds":\#(seconds),"nanos":0},"status":"VALUE_SET"}}"#
    }

    static func readings(_ vin: String) -> [String: JSONValue]? {
        let now = Int(Date().timeIntervalSince1970) - 120
        func reading(_ value: String, _ unit: String? = nil) -> String { timestamped(value, unit: unit, at: now) }
        let tyres = ["front_left": "2.4", "front_right": "2.5", "rear_left": "2.6", "rear_right": "2.6"]
            .map { #""tirepressure_\#($0.key)":\#(reading($0.value, "BAR"))"# }
        var fields = tyres + [
            #""vehicle_health_status":{"value":"GREEN"}"#, #""warningbrakefluid":{"value":false}"#,
            #""doorlockstatusvehicle":\#(reading(#""VEHICLE_EXTERNAL_LOCKED""#))"#,
        ]
        switch vin {
        case "DEMO-G":
            fields += [
                #""odo":\#(reading("32870", "KILOMETERS"))"#, #""tanklevelpercent":\#(reading("61", "PERCENT"))"#,
                #""rangeliquid":\#(reading("481", "KILOMETERS"))"#, #""window_status_overall":{"value":"CLOSED"}"#,
                #""engine_state":\#(reading(#""NOT_RUNNING""#))"#,
                #""position_lat":\#(reading("40.4154"))"#, #""position_long":\#(reading("-3.7074"))"#,
                #""position_heading":\#(reading("90"))"#,
            ]
        case "DEMO-EQE":
            fields += [
                #""odo":\#(reading("18405", "KILOMETERS"))"#, #""soc":\#(reading("72", "PERCENT"))"#,
                #""max_soc":\#(reading("80", "PERCENT"))"#, #""chargingactive":\#(reading("true"))"#,
                #""chargingstatus":\#(reading(#""CHARGING""#))"#, #""rangeelectric":\#(reading("356", "KILOMETERS"))"#,
                #""precond_active":\#(reading("false"))"#,
                #""window_status_overall":{"value":"INTERMEDIATE"}"#,
            ]
        case "DEMO-C":
            fields += [
                #""odo":\#(reading("9120", "KILOMETERS"))"#, #""soc":\#(reading("54", "PERCENT"))"#,
                #""tanklevelpercent":\#(reading("38", "PERCENT"))"#, #""rangeelectric":\#(reading("61", "KILOMETERS"))"#,
                #""rangeliquid":\#(reading("402", "KILOMETERS"))"#, #""window_status_overall":{"value":"CLOSED"}"#,
            ]
        default: return nil
        }
        let json = "{" + fields.joined(separator: ",") + "}"
        return try? JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8))
    }

    static func vep(_ vehicles: [String]) -> [StatusChange]? {
        guard vehicles.contains("DEMO-EQE"),
              let readings = try? JSONDecoder().decode([String: JSONValue].self,
                  from: Data(#"{"demoChargingProfile":{"string_value":"Carga doméstica","changed":true}}"#.utf8))
        else { return nil }
        return [StatusChange(identifier: "DEMO-EQE", full: false, readings: readings)]
    }

    // MARK: Requests

    /// The response for a simulated request: status and body.
    static func respond(host: String, path: String) -> (Int, String) {
        let account = host.replacingOccurrences(of: ".demo.invalid", with: "")
        let parts = path.split(separator: "/").map(String.init)
        if path == "/v2/vehicles", let garage = garage(account) { return (200, garage) }
        if parts.count == 4, parts[0] == "v3", parts[3] == "consumption", let body = consumption[parts[2]] { return (200, body) }
        if parts.count == 5, parts[0] == "v1", parts[3] == "capabilities", parts[4] == "commands", vehicles[parts[2]] != nil {
            return (200, capabilities(parts[2]))
        }
        if parts.count == 4, parts[3] == "softwareupdate", vehicles[parts[2]] != nil { return (200, updates) }
        // Photos from the app's own artwork: the G-Class cut-out as the G's exterior and the
        // overhead car as every top view. The C has no photos, so its placeholders show too.
        if parts.count == 4, parts[0] == "v1", parts[3] == "images", parts[2] == "DEMO-G" {
            return (200, #"[{"imageKey":"BE040-A27","url":"https://imagenes.demo.invalid/GClass.png"}]"#)
        }
        if parts.count == 4, parts[0] == "v2", parts[3] == "topviewimage", ["DEMO-G", "DEMO-EQE"].contains(parts[2]) {
            return (200, #"{"url":"https://imagenes.demo.invalid/MapCar.png","eTag":"demo"}"#)
        }
        return (404, "{}")
    }

    /// Image bytes from Merche/Assets.xcassets for the demo photo links.
    static func image(_ path: String) -> Data? {
        let name = path.split(separator: "/").last.map { String($0.dropLast(".png".count)) } ?? ""
        guard ["GClass", "MapCar"].contains(name),
              let catalog = Bundle.resources.url(forResource: "Assets", withExtension: "xcassets") else { return nil }
        return try? Data(contentsOf: catalog.appending(path: name + ".imageset/imagen.png"))
    }
}

/// Serves DemoData for the demo's MercedesService sessions.
private final class DemoTransport: URLProtocol {
    // Claim every request, so one for another host fails here instead of reaching it.
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host?.hasSuffix(".demo.invalid") == true else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (code, body) = DemoData.respond(host: url.host ?? "", path: url.path)
        var status = code
        var data = Data(body.utf8)
        var headers = ["Content-Type": "application/json"]
        if url.host == "imagenes.demo.invalid" {
            if let image = DemoData.image(url.path) {
                (status, data, headers) = (200, image, ["Content-Type": "image/png", "ETag": "\"demo\""])
            } else {
                (status, data) = (404, Data())
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
