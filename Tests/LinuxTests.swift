#if os(Linux)
import CAdwaita
import CSecret
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

/// Tests for the Linux replacements in Linux/Shims.
final class LinuxTests: XCTestCase {
    // The same package as VehicleImageTests: a car and an open front-left door.
    private static let topViewPackage = Data(base64Encoded: "UEsDBBQAAAAIALROjF0MjIyuYAAAAGMAAAAjAAAAdmlld3MvbW9kZWxfZG9vcl9mcm9udGxlZnRfb3Blbi5wbmfrDPBz5+WS4mJgYOD19HAJAtIiQKzBwQYk/xneug2ktDxdHEMq5iQnSLAuThAR4GRJb/t3vM2dV8Z0wjy2vqZAAy63gxoSrMpMDAzz38YvvG3ufheoi8HT1c9lnVNCEwBQSwMEFAAAAAgAtE6MXV1ISKVaAAAAZwAAABMAAAB2aWV3cy9tb2RlbF9jYXIucG5n6wzwc+flkuJiYGDg9fRwCQLSIkCswcEGJP8Z3roNpPQ8XRxDKuYkJ0iwmjA2GTv/F25255UxLbhyIJAZmSHJ1sc0iYFhsnnt/DcaV3YDdTJ4uvq5rHNKaAIAUEsBAhQDFAAAAAgAtE6MXQyMjK5gAAAAYwAAACMAAAAAAAAAAAAAAIABAAAAAHZpZXdzL21vZGVsX2Rvb3JfZnJvbnRsZWZ0X29wZW4ucG5nUEsBAhQDFAAAAAgAtE6MXV1ISKVaAAAAZwAAABMAAAAAAAAAAAAAAIABoQAAAHZpZXdzL21vZGVsX2Nhci5wbmdQSwUGAAAAAAIAAgCSAAAALAEAAAAA")!

    func testTopViewPackageMatchesMacOSLayout() throws {
        let photo = try VehiclePhoto(id: URL(string: "https://imagenes.invalid/cenital.zip")!, view: .topView,
                                     download: Self.topViewPackage)
        XCTAssertNotNil(photo.mapSilhouette)
        let layer = try XCTUnwrap(photo.topViewLayers["door_frontleft_open"])
        XCTAssertEqual(layer.frameRect.minX, -0.4, accuracy: 0.001)
        XCTAssertEqual(layer.frameRect.minY, 6.0 / 32.0, accuracy: 0.001)
        XCTAssertEqual(layer.frameRect.width, 0.6, accuracy: 0.001)
        XCTAssertNotNil(PixelBuffer(layer.image))
    }

    func testInvalidImagesAreRejected() {
        let url = URL(string: "https://imagenes.invalid/x")!
        XCTAssertThrowsError(try VehiclePhoto(id: url, view: .exterior, download: Data("No disponible".utf8)))
        XCTAssertThrowsError(try VehiclePhoto(id: url, view: .topView, download: Data([0x50, 0x4b, 0x03, 0x04, 0])))
    }

    func testTransparencyNeedsATranslucentPixel() throws {
        let url = URL(string: "https://imagenes.invalid/x")!
        // 1×1 RGBA with alpha 0, and 2×1 RGB without an alpha channel.
        let clear = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=")!
        let opaque = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGP4z8AARAAI/gH/xp559wAAAABJRU5ErkJggg==")!
        XCTAssertTrue(try VehiclePhoto(id: url, view: .exterior, download: clear).hasTransparency)
        XCTAssertFalse(try VehiclePhoto(id: url, view: .exterior, download: opaque).hasTransparency)
    }

    func testLanguagesFollowGettextPrecedence() {
        XCTAssertEqual(Locale.environmentLanguages(["LANGUAGE": "ca:es", "LANG": "en_US.UTF-8"]), ["ca", "es", "en-US"])
        XCTAssertEqual(Locale.environmentLanguages(["LC_ALL": "de_DE.UTF-8@euro", "LANG": "fr_FR.UTF-8"]), ["de-DE"])
        XCTAssertEqual(Locale.environmentLanguages(["LC_ALL": "C", "LANGUAGE": "es"]), [])
        XCTAssertEqual(Locale.environmentLanguages([:]), [])
        XCTAssertEqual(Language.preferred(Locale.environmentLanguages(["LANGUAGE": "pt_PT:en"])), .pt)
    }

    func testRegionComesFromTheLocale() {
        XCTAssertEqual(Locale.environmentRegion(["LANG": "es_ES.UTF-8"]), "ES")
        XCTAssertEqual(Locale.environmentRegion(["LC_ALL": "de_AT", "LANG": "es_ES.UTF-8"]), "AT")
        XCTAssertNil(Locale.environmentRegion(["LANG": "C.UTF-8"]))
        XCTAssertNil(Locale.environmentRegion(["LANG": "es"]))
        // KDE: English interface with Spanish regional settings.
        XCTAssertEqual(Locale.environmentRegion(["LANG": "en_US.utf8", "LC_ADDRESS": "es_ES.utf8", "LC_TIME": "es_ES.utf8"]), "ES")
        XCTAssertEqual(Locale.environmentRegion(["LANG": "en_US.utf8", "LC_ADDRESS": "C.UTF-8", "LC_MONETARY": "pt_PT.utf8"]), "PT")
    }

    func testServiceLocaleIsAValidLanguageTag() {
        func tag(_ environment: [String: String]) -> String {
            let locale = Locale.environmentLocale(environment)
            return [locale.language.languageCode?.identifier, locale.language.region?.identifier].compactMap { $0 }.joined(separator: "-")
        }
        // KDE: English interface with Spanish regional settings, as on the developer's machine.
        XCTAssertEqual(tag(["LANG": "en_US.utf8", "LC_ADDRESS": "es_ES.utf8"]), "en-US")
        XCTAssertEqual(tag(["LC_ALL": "de_AT.UTF-8", "LANG": "en_US.utf8"]), "de-AT")
        XCTAssertEqual(tag(["LANGUAGE": "pt"]), "pt")
        XCTAssertEqual(tag(["LANG": "C.UTF-8", "LANGUAGE": "pt"]), "es") // gettext ignores LANGUAGE in the C locale
        XCTAssertEqual(tag([:]), "es")
        // Linux Foundation's own current locale has region 001, which the service rejects.
        XCTAssertNotEqual(Locale.environmentLocale(["LANG": "en_US.utf8"]).language.region?.identifier, "001")
    }

    func testServiceRequestsSendAValidLocale() async throws {
        let connection = try Connection(base: "https://garaje.invalid", consumption: "", events: nil, token: "prueba", country: "ES")
        let service = MercedesService(connection)
        defer { service.close() }
        let request = try await service.serviceRequest(URL(string: "https://garaje.invalid/v2/vehicles")!)
        let locale = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Locale"))
        XCTAssertNotNil(locale.range(of: "^[a-z]{2,3}-[A-Z]{2}$", options: .regularExpression), locale)
    }

    /// A token refresh that finds the session just before sign-out deletes it must not
    /// store it again. The hook pauses the refresh between its lookup and its write.
    @MainActor
    func testRefreshDuringSignOutDoesNotRestoreTheSession() throws {
        for memory in [false, true] {
            MercedesKeychain.useMemoryStorage(memory)
            defer { MercedesKeychain.useMemoryStorage(false) }
            let suite = "com.merche.pruebas." + UUID().uuidString
            let keychain = MercedesKeychain(service: suite).forAccount("cuenta")
            let directory = FileManager.default.temporaryDirectory.appending(path: suite)
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer {
                try? keychain.delete()
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            let saved = SavedSession(clientID: "cliente", sessionID: UUID(),
                                     tokens: .init(access_token: "anterior", token_type: "Bearer", expires_in: 3600, refresh_token: "r"),
                                     expiresAt: .distantFuture)
            try keychain.save(saved)
            var refreshed = saved
            refreshed.tokens = .init(access_token: "renovado", token_type: "Bearer", expires_in: 3600, refresh_token: "r")

            // Without sign-out, the refresh replaces the stored tokens.
            try keychain.update(refreshed)
            XCTAssertEqual(try keychain.read()?.tokens.access_token, "renovado")

            let store = GarageStore(directory: directory, defaults: defaults)
            var signedOut = false
            MercedesKeychain.afterUpdateLookup = {
                MainActor.assumeIsolated {
                    MercedesSignIn(keychain: MercedesKeychain(service: suite)).signOut(in: store, account: "cuenta")
                    signedOut = true
                }
            }
            defer { MercedesKeychain.afterUpdateLookup = nil }
            XCTAssertThrowsError(try keychain.update(refreshed)) { XCTAssertTrue($0 is CancellationError, "\($0)") }
            XCTAssertTrue(signedOut)
            XCTAssertNil(store.warning)
            XCTAssertNil(try keychain.read())
            XCTAssertEqual(try MercedesKeychain(service: suite).accounts(), [])
        }
    }

    /// MERCHE_DEMO must not reach the keyring or Mercedes me: not when opening account
    /// details, not when signing out, and not when importing and closing a snapshot,
    /// which returns to the simulated garage instead of restoring saved accounts.
    @MainActor
    func testDemoStaysAwayFromTheKeyringAndMercedesMe() async throws {
        let calls = MercedesKeychain.secretServiceCalls
        let store = try XCTUnwrap(DemoService.makeStore(enabled: true))
        defer {
            DemoService.finish()
            MercedesKeychain.useMemoryStorage(false)
        }
        XCTAssertTrue(DemoService.isActive)
        let access = MercedesSignIn()
        let failure = await DemoService.connectAccounts()
        XCTAssertNil(failure)
        XCTAssertEqual(store.source, .service)
        let demo = Set(store.garage.vehicles.map(\.id))
        XCTAssertEqual(demo.count, 3)

        // Account details ask whether the session is saved.
        XCTAssertEqual(access.saved("demo-personal"), false)
        XCTAssertNil(access.restore(in: store))

        let file = try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json"))
        try store.importSnapshot(file)
        guard case .file = store.source else { return XCTFail("\(store.source)") }
        await DemoService.closeFile(access: access)
        XCTAssertEqual(store.source, .service)
        XCTAssertEqual(Set(store.garage.vehicles.map(\.id)), demo)
        XCTAssertEqual(Set(store.accounts.map(\.id)), ["demo-personal", "demo-trabajo"])

        access.signOut(in: store, account: "demo-trabajo")
        XCTAssertNil(store.warning)
        XCTAssertEqual(store.accounts.map(\.id), ["demo-personal"])
        XCTAssertEqual(MercedesKeychain.secretServiceCalls, calls)

        // The simulated transport answers every request and refuses hosts outside the demo.
        // An .invalid host proves it without reaching Mercedes me if this ever regresses.
        let session = DemoService.session()
        do {
            _ = try await session.data(from: URL(string: "https://garaje.invalid/v2/vehicles")!)
            XCTFail("The demo transport let a request through")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cannotConnectToHost)
        }
    }

    /// Choosing departure in the preconditioning form rebuilds its fields. The validation
    /// message must survive each rebuild: it used to be freed with the old fields and then
    /// updated, which logged GTK criticals.
    @MainActor
    func testCommandFormKeepsItsValidationAcrossRebuilds() throws {
        try GTKTestSupport.start()
        let id = "ZEV_PRECONDITIONING_START"
        let control = try XCTUnwrap(CommandDefinition.all.first { $0.id == id })
        let contract = try XCTUnwrap(CommandContract.contracts[id])
        let capability = try JSONDecoder().decode(CommandCapability.self, from: Data(#"""
            {"commandName":"ZEV_PRECONDITIONING_START","isAvailable":true,"parameters":[
             {"parameterName":"TYPE","allowedEnums":["NOW","DEPARTURE"]},
             {"parameterName":"DEPARTURE_TIME","minValue":0,"maxValue":1439,"steps":15}]}
            """#.utf8))
        let vehicle = try JSONDecoder().decode(Vehicle.self, from: Data(#"{"vin":"PRUEBA","carline":"EQE 350+"}"#.utf8))
        let suite = "com.merche.pruebas." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = GarageStore(directory: directory, defaults: defaults)
        let form = ControlsForm(store: store, parent: nil, vehicle: vehicle, account: nil, control: control, contract: contract,
                                capability: capability, revision: UUID(), uncertain: false, schedule: nil) {}
        defer { form.close() }
        GTKTestSupport.drain()
        let criticals = GTKTestSupport.criticals
        for value in ["DEPARTURE", "NOW", "DEPARTURE", "NOW", "DEPARTURE"] {
            form.choose("TYPE", value)
            GTKTestSupport.drain()
            let label = form.validationLabel
            XCTAssertTrue(gtk_widget_is_ancestor(label, form.widget) != 0, value)
            // Departure needs a time, so validation shows until one is chosen.
            XCTAssertEqual(gtk_widget_get_visible(label) != 0, value == "DEPARTURE", value)
        }
        XCTAssertEqual(GTKTestSupport.criticals, criticals, "GTK logged criticals")
    }

    /// The imported snapshot opens again at the next launch, and stays closed once closed.
    /// Each step runs in its own process, as separate launches of the app would.
    func testSnapshotChoiceSurvivesRelaunch() throws {
        let suite = "com.merche.pruebas." + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plist = folder.appending(path: "config/\(suite).plist")
        for step in ["import", "reopen", "closed"] {
            let child = Process()
            child.executableURL = URL(filePath: "/proc/self/exe")
            child.arguments = ["MercheTests.LinuxTests/testPreferencesInChildProcess"]
            var environment = ProcessInfo.processInfo.environment
            environment["MERCHE_PREFERENCES_STEP"] = step
            environment["MERCHE_PREFERENCES_DIR"] = folder.path
            environment["MERCHE_PREFERENCES_SUITE"] = suite
            environment["XDG_CONFIG_HOME"] = folder.appending(path: "config").path
            child.environment = environment
            let output = Pipe()
            child.standardOutput = output
            child.standardError = output
            try child.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, 0, "\(step):\n\(text)")
            XCTAssertTrue(text.contains("Executed 1 test, with 0 failures"), "\(step):\n\(text)")
            let saved = (try? Data(contentsOf: plist)).flatMap {
                try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
            }
            // The second launch closes the snapshot, so only the first leaves it saved.
            XCTAssertEqual(saved?["ultimaImportacion"] as? String, step == "import" ? "Sample Garage.json" : nil, step)
        }
    }

    /// One launch of testSnapshotChoiceSurvivesRelaunch. It does nothing in a normal test run.
    @MainActor
    func testPreferencesInChildProcess() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let step = environment["MERCHE_PREFERENCES_STEP"], let folder = environment["MERCHE_PREFERENCES_DIR"],
              let suite = environment["MERCHE_PREFERENCES_SUITE"] else { return }
        MercedesKeychain.useMemoryStorage()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = GarageStore(directory: URL(filePath: folder).appending(path: "datos"), defaults: defaults)
        switch step {
        case "import":
            XCTAssertEqual(store.source, .empty)
            try store.openSnapshot(try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json")))
        case "reopen":
            XCTAssertEqual(store.source, .file("Sample Garage.json"))
            XCTAssertFalse(store.garage.vehicles.isEmpty)
            store.closeSnapshot(access: MercedesSignIn(keychain: MercedesKeychain(service: suite)))
            XCTAssertEqual(store.source, .empty)
        default:
            XCTAssertEqual(store.source, .empty)
            XCTAssertTrue(store.garage.vehicles.isEmpty)
        }
    }

    /// Snapshots and the telemetry history stay private even with a permissive umask: in an
    /// existing folder, after a second atomic import and for SQLite's journal files.
    @MainActor
    func testDataFilesArePrivate() throws {
        let previous = umask(0o022)
        defer { umask(previous) }
        let manager = FileManager.default
        func mode(_ url: URL) throws -> Int {
            try XCTUnwrap(manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        }
        let suite = "com.merche.pruebas." + UUID().uuidString
        let base = manager.temporaryDirectory.appending(path: suite)
        defer { try? manager.removeItem(at: base) }
        // A data folder left readable by an earlier version, and no cache folder yet.
        let share = base.appending(path: "share"), data = share.appending(path: "Merche")
        try manager.createDirectory(at: data.appending(path: "Instantaneas"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: data.appending(path: "Instantaneas/cuenta.json"))
        XCTAssertEqual(try mode(data), 0o755)
        XCTAssertEqual(try mode(data.appending(path: "Instantaneas/cuenta.json")), 0o644)
        let cache = base.appending(path: "cache/Merche")

        try PrivateFiles.protect(data: data, cache: cache)
        XCTAssertEqual(try mode(data), 0o700)
        XCTAssertEqual(try mode(data.appending(path: "Instantaneas")), 0o700)
        XCTAssertEqual(try mode(data.appending(path: "Instantaneas/cuenta.json")), 0o600)
        XCTAssertEqual(try mode(cache), 0o700)
        // The folders above keep their permissions.
        XCTAssertEqual(try mode(share), 0o755)
        XCTAssertEqual(try mode(base.appending(path: "cache")), 0o755)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GarageStore(directory: data, defaults: defaults)
        let file = try XCTUnwrap(Bundle.fixtures.url(forResource: "Sample Garage", withExtension: "json"))
        for _ in 0..<2 {
            try store.importSnapshot(file)
            XCTAssertEqual(try mode(data.appending(path: "garaje.json")), 0o600)
        }
        let reading = HistoryEntry(vehicle: "PRUEBA", name: "Prueba", branch: "VEP", key: "soc", unitSymbol: "%",
                                   value: .int(80), number: 80, segment: UUID())
        store.telemetryHistory.save([reading], at: .now) { XCTFail("\($0)") }
        store.telemetryHistory.waitForWrites()
        var files: [String] = []
        for case let item as URL in try XCTUnwrap(manager.enumerator(at: data, includingPropertiesForKeys: [.isDirectoryKey])) {
            let directory = try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            XCTAssertEqual(try mode(item), directory ? 0o700 : 0o600, item.lastPathComponent)
            files.append(item.lastPathComponent)
        }
        XCTAssertTrue(files.contains("telemetria.sqlite"), "\(files)")
        XCTAssertTrue(files.contains("telemetria.sqlite-wal"), "\(files)")
    }

    /// A signal received after the Telemetry page opens must reach the history panel's
    /// filter without switching vehicles, and the full catalogue must lift the filter, while
    /// the chosen period stays. The page used to keep its first panel and filter.
    @MainActor
    func testHistoryFollowsNewSignalsAndTheCatalogue() async throws {
        try GTKTestSupport.start()
        let store = try XCTUnwrap(DemoService.makeStore(enabled: true))
        defer {
            DemoService.finish()
            MercedesKeychain.useMemoryStorage(false)
        }
        await DemoService.connectAccounts()
        let vehicle = try XCTUnwrap(store.garage.vehicles.first { $0.identifiers.contains("DEMO-EQE") })
        store.selected = vehicle.id
        let page = TelemetryPage()
        g_object_ref_sink(UnsafeMutableRawPointer(page.widget))
        defer { g_object_unref(UnsafeMutableRawPointer(page.widget)) }
        page.store = store

        page.render(vehicle)
        let first = try XCTUnwrap(page.historyContent?.signals)
        let firstPanel = try XCTUnwrap(page.history)
        let state = HistoryPanel.state(store: store, vehicle: vehicle.id)
        XCTAssertEqual(state.receivedSignals, first)
        state.range = .week

        // A delta with a signal the EQE hadn't sent.
        let reading = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
            {"value":61,"unit":"PERCENT","metadata":{"timestamp":{"seconds":1765000000,"nanos":0},"status":"VALUE_SET"}}
            """#.utf8))
        let change = StatusChange(identifier: "DEMO-EQE", full: false, readings: ["tanklevelpercent": reading])
        store.receive(StatusEvent(branch: .typed, sequence: nil, changes: [change]), account: "demo-personal")
        page.render(vehicle)
        let second = try XCTUnwrap(page.historyContent?.signals)
        XCTAssertTrue(second.isStrictSuperset(of: first), "\(second.subtracting(first))")
        XCTAssertNotEqual(page.history, firstPanel)
        XCTAssertEqual(state.receivedSignals, second)
        XCTAssertEqual(state.range, .week)

        // The full catalogue offers every signal, as on macOS.
        gtk_drop_down_set_selected(cast(page.selection), 1)
        page.render(vehicle)
        XCTAssertEqual(page.historyContent?.vehicle, vehicle.id)
        XCTAssertNil(page.historyContent?.signals ?? nil)
        XCTAssertNotNil(page.history)
        XCTAssertNil(state.receivedSignals)
        XCTAssertEqual(state.range, .week)
        GTKTestSupport.drain()
    }

    /// Web Mercator tiles stop at about ±85.05°. Beyond, such as at the poles, the map must
    /// not be drawn, and the Summary page shows the coordinates as text instead.
    @MainActor
    func testMapSkipsLocationsOutsideWebMercator() throws {
        func reading(_ value: Double) -> JSONValue {
            .map(["value": .decimal(value), "metadata": .map(["status": .string("VALUE_SET"), "timestamp": .map(["seconds": .int(10)])])])
        }
        let vehicle = try JSONDecoder().decode(Vehicle.self, from: Data(#"{"vin":"PRUEBA","carline":"EQE 350+"}"#.utf8))
        for latitude in [90.0, -90.0, 85.1] {
            let pole = try XCTUnwrap(VehicleLocation(latitude: reading(latitude), longitude: reading(12)))
            XCTAssertNil(VehicleMapView.project(latitude: pole.latitude, longitude: pole.longitude, zoom: 18), "\(latitude)")
            XCTAssertNil(VehicleMapView.widget(vehicle: vehicle, location: pole, silhouette: nil), "\(latitude)")
        }
        XCTAssertNil(VehicleMapView.project(latitude: .nan, longitude: 0, zoom: 3))

        let centre = try XCTUnwrap(VehicleMapView.project(latitude: 0, longitude: 0, zoom: 0))
        XCTAssertEqual(centre.x, 128, accuracy: 0.001)
        XCTAssertEqual(centre.y, 128, accuracy: 0.001)
        // An ordinary location in Madrid, at the default zoom of 18.
        let madrid = try XCTUnwrap(VehicleMapView.project(latitude: 40.4168, longitude: -3.7038, zoom: 18))
        XCTAssertEqual(Int(madrid.x / 256), 128_374)
        XCTAssertEqual(Int(madrid.y / 256), 98_844)
        XCTAssertNotNil(VehicleMapView.project(latitude: VehicleMapView.maximumLatitude, longitude: 180, zoom: 19))

        // The ordinary location gets a map. Building it needs GTK.
        try GTKTestSupport.start()
        let location = try XCTUnwrap(VehicleLocation(latitude: reading(40.4168), longitude: reading(-3.7038)))
        let map = try XCTUnwrap(VehicleMapView.widget(vehicle: vehicle, location: location, silhouette: nil))
        g_object_ref_sink(UnsafeMutableRawPointer(map))
        g_object_unref(UnsafeMutableRawPointer(map))
    }

    /// Signing out while the keyring is locked must report it and keep the account, not
    /// leave the session behind silently. It locks a keyring, so it runs in its own D-Bus
    /// session with its own GNOME Keyring and a scratch home: never the desktop's.
    func testSignOutReportsALockedKeyring() throws {
        let tools = ["dbus-run-session", "gnome-keyring-daemon"].map { tool in
            ["/usr/bin", "/bin"].contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(tool)") }
        }
        guard !tools.contains(false) else {
            if ProcessInfo.processInfo.environment["CI"] != nil { return XCTFail("CI needs dbus and gnome-keyring") }
            throw XCTSkip("Needs dbus-run-session and gnome-keyring-daemon")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "merche-llavero-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var environment = ["PATH": "/usr/bin:/bin", "LANGUAGE": "es", "LANG": "C.UTF-8",
                           "MERCHE_KEYRING_STEP": "1", "MERCHE_KEYRING_PASSWORD": "prueba-" + UUID().uuidString]
        for (name, path) in [("HOME", "home"), ("XDG_DATA_HOME", "data"), ("XDG_CONFIG_HOME", "config"),
                             ("XDG_CACHE_HOME", "cache"), ("XDG_RUNTIME_DIR", "run")] {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            environment[name] = url.path
        }
        let binary = try FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")
        let child = Process()
        child.executableURL = URL(filePath: "/usr/bin/env")
        child.arguments = ["dbus-run-session", "--", "sh", "-c",
                           #"printf %s "$MERCHE_KEYRING_PASSWORD" | gnome-keyring-daemon --unlock --components=secrets >/dev/null && exec "$0" "$1""#,
                           binary, "MercheTests.LinuxTests/testLockedKeyringInChildProcess"]
        child.environment = environment
        let output = Pipe()
        child.standardOutput = output
        child.standardError = output
        try child.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        child.waitUntilExit()
        XCTAssertEqual(child.terminationStatus, 0, text)
        XCTAssertTrue(text.contains("Executed 1 test, with 0 failures"), text)
    }

    /// The private keyring part of testSignOutReportsALockedKeyring. It does nothing in a normal test run.
    @MainActor
    func testLockedKeyringInChildProcess() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MERCHE_KEYRING_STEP"] != nil else { return }
        let suite = "com.merche.pruebas." + UUID().uuidString
        let keychain = MercedesKeychain(service: suite)
        let saved = SavedSession(clientID: "cliente", sessionID: UUID(),
                                 tokens: .init(access_token: "sintetico", token_type: "Bearer", expires_in: 3600, refresh_token: nil),
                                 expiresAt: .distantFuture)
        try keychain.forAccount("cuenta").save(saved)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = GarageStore(directory: FileManager.default.temporaryDirectory.appending(path: suite), defaults: defaults)
        store.prepareAccount("cuenta")

        // Lock the default collection, as after a screen lock or a timeout.
        var error: UnsafeMutablePointer<GError>?
        let service = try XCTUnwrap(secret_service_get_sync(SECRET_SERVICE_NONE, nil, &error))
        let collection = try XCTUnwrap(secret_collection_for_alias_sync(service, "default", SECRET_COLLECTION_NONE, nil, &error))
        let objects = g_list_append(nil, UnsafeMutableRawPointer(collection))
        XCTAssertNotEqual(secret_service_lock_sync(service, objects, nil, nil, &error), 0)
        XCTAssertNil(error)
        XCTAssertNotEqual(secret_collection_get_locked(collection), 0)

        let access = MercedesSignIn(keychain: keychain)
        access.signOut(in: store, account: "cuenta")
        XCTAssertEqual(store.warning, KeyringLocked().localizedDescription)
        XCTAssertEqual(store.accounts.map(\.id), ["cuenta"])
        XCTAssertEqual(try keychain.accounts(), ["cuenta"])

        g_list_free(objects)
        g_object_unref(UnsafeMutableRawPointer(collection))
        g_object_unref(UnsafeMutableRawPointer(service))
    }

    /// Closing File → Local telemetry history while it reads the database must not leave
    /// the read to update the destroyed window. It used to keep the archive alive and log
    /// GTK criticals from its destroyed content box.
    @MainActor
    func testClosingTheArchiveDuringItsReadLeavesItsWidgetsAlone() async throws {
        try GTKTestSupport.start()
        let suite = "com.merche.pruebas." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = GarageStore(directory: directory, defaults: defaults)
        var finishRead: CheckedContinuation<[HistoryVehicle], Error>?
        weak var archive: TelemetryArchiveWindow?
        let window: Widget = try {
            let opened = TelemetryArchiveWindow(store: store, parent: nil) {
                try await withCheckedThrowingContinuation { finishRead = $0 }
            }
            opened.present()
            archive = opened
            return try XCTUnwrap(opened.window)
        }()
        for _ in 0..<100 where finishRead == nil {
            GTKTestSupport.drain()
            try await Task.sleep(for: .milliseconds(10))
        }
        let read = try XCTUnwrap(finishRead, "The archive didn't start reading")
        gtk_window_destroy(cast(window))
        GTKTestSupport.drain()
        let criticals = GTKTestSupport.criticals
        read.resume(returning: [])
        for _ in 0..<20 {
            GTKTestSupport.drain()
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(GTKTestSupport.criticals, criticals, "GTK logged criticals")
        XCTAssertNil(archive, "The closed window should release the archive")
    }

    /// The demo keeps its settings to itself: its language, debug mode and account names
    /// work while it runs, and the next normal launch still has the user's choices.
    /// Each launch is its own process, with a scratch preferences folder.
    func testDemoKeepsItsPreferencesToItself() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "merche-ajustes-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = folder.appending(path: "config")
        func savedLanguages() -> [String] {
            let files = (try? FileManager.default.contentsOfDirectory(at: config, includingPropertiesForKeys: nil)) ?? []
            return files.compactMap { file in
                (try? Data(contentsOf: file)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["idioma"] as? String
            }
        }
        for step in ["normal", "demo", "again"] {
            let child = Process()
            child.executableURL = URL(filePath: "/proc/self/exe")
            child.arguments = ["MercheTests.LinuxTests/testDemoPreferencesInChildProcess"]
            var environment = ProcessInfo.processInfo.environment
            environment["MERCHE_DEBUG"] = nil
            environment["MERCHE_DEMO_PREFERENCES_STEP"] = step
            environment["MERCHE_DEMO_PREFERENCES_DIR"] = folder.path
            environment["XDG_CONFIG_HOME"] = config.path
            child.environment = environment
            let output = Pipe()
            child.standardOutput = output
            child.standardError = output
            try child.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, 0, "\(step):\n\(text)")
            XCTAssertTrue(text.contains("Executed 1 test, with 0 failures"), "\(step):\n\(text)")
            // Only the user's French choice reaches the disk.
            XCTAssertEqual(savedLanguages(), ["fr"], step)
        }
    }

    /// One launch of testDemoKeepsItsPreferencesToItself. It does nothing in a normal test run.
    @MainActor
    func testDemoPreferencesInChildProcess() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let step = environment["MERCHE_DEMO_PREFERENCES_STEP"], let folder = environment["MERCHE_DEMO_PREFERENCES_DIR"] else { return }
        let store = GarageStore(directory: URL(filePath: folder).appending(path: "datos"), defaults: .standard)
        switch step {
        case "normal":
            LanguagePreferences.shared.selection = .fr
            store.savePreferences()
        case "demo":
            XCTAssertEqual(LanguagePreferences.shared.selection, .fr)
            let demo = try XCTUnwrap(DemoService.makeStore(enabled: true))
            defer { MercedesKeychain.useMemoryStorage(false) }
            XCTAssertNil(LanguagePreferences.shared.selection, "The demo starts with its own preferences")
            // As the language picker and the Settings switches do.
            LanguagePreferences.shared.selection = .de
            XCTAssertEqual(Language.current, .de)
            demo.defaults.set(true, forKey: "modoDepuracion")
            demo.defaults.set(false, forKey: "mostrarCuenta")
            XCTAssertTrue(MainWindow.debugging(in: demo.defaults))
            XCTAssertFalse(MainWindow.showsAccount(in: demo.defaults))
            XCTAssertFalse(MainWindow.debugging(in: .standard))
            XCTAssertTrue(MainWindow.showsAccount(in: .standard))
            // MainWindow.shutdown.
            demo.savePreferences()
            DemoService.finish()
            XCTAssertEqual(LanguagePreferences.shared.selection, .fr)
        default:
            XCTAssertEqual(LanguagePreferences.shared.selection, .fr)
            XCTAssertFalse(MainWindow.debugging(in: .standard))
            XCTAssertTrue(MainWindow.showsAccount(in: .standard))
        }
    }

    func testSHA256MatchesKnownDigest() {
        let digest = SHA256.hash(data: Data("abc".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testPublishedNotifiesObservers() {
        final class Model: ObservableObject { @Published var value = 0 }
        let model = Model()
        var notified = 0
        let token = model.objectWillChange.observe { notified += 1 }
        model.value = 1
        model.value = 2
        XCTAssertEqual(notified, 2)
        token.cancel()
        model.value = 3
        XCTAssertEqual(notified, 2)
    }
}

/// Starts GTK for tests that build widgets, and counts the criticals GLib logs.
/// Without a display the tests are skipped, unless MERCHE_REQUIRE_DISPLAY is set, as on CI.
@MainActor
enum GTKTestSupport {
    nonisolated(unsafe) static var criticals = 0
    private static var started: Bool?

    static func start() throws {
        if started == nil {
            // Accessibility registration fails without a desktop session and logs criticals.
            setenv("GTK_A11Y", "none", 0)
            started = gtk_init_check() != 0
            if started == true {
                adw_init()
                g_log_set_writer_func({ level, fields, count, _ in
                    if level.rawValue & (1 << 3) != 0 { GTKTestSupport.criticals += 1 } // G_LOG_LEVEL_CRITICAL
                    return g_log_writer_default(level, fields, count, nil)
                }, nil, nil)
            }
        }
        guard started == true else {
            if ProcessInfo.processInfo.environment["MERCHE_REQUIRE_DISPLAY"] != nil { throw GTKUnavailable() }
            throw XCTSkip("GTK needs a display")
        }
    }

    /// Runs pending idle callbacks, such as a scheduled rebuild.
    static func drain() {
        while g_main_context_iteration(nil, 0) != 0 {}
    }

    struct GTKUnavailable: Error {}
}
#endif
