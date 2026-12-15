import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

@MainActor
final class GarageStore: ObservableObject {
    enum Source: Equatable {
        case empty, file(String), service
    }

    struct Point: Identifiable {
        let timestamp: Date
        let value: Double
        let segment: UUID
        var id: Date { timestamp }
    }

    // The keychain owns the account ID. The revision changes whenever the channel reopens.
    @MainActor
    fileprivate final class Session {
        let revision = UUID()
        let account: String
        let service: MercedesService?
        var imageCache: ImageCache = .standard
        let controls: VehicleControls
        let access: String?
        var snapshot: ServiceSnapshot
        var data: Snapshot {
            get { snapshot.data }
            _modify { yield &snapshot.data }
        }
        private(set) var isCurrent = true
        var channel: Task<Void, Never>?
        // Persisted state cannot satisfy a query in a new session.
        var receivedConsumption: Set<String> = []
        var changes: [String: Int] = [:]
        var receivedByChannel: [String: Set<StatusEvent.Branch>] = [:]
        var savedKeys: [String: [StatusEvent.Branch: Set<String>]] = [:]
        var queryWarnings: [String: String] = [:]
        var channelError: String?
        var attempts = 0
        var sequences: [StatusEvent.Branch: Int64] = [:]
        var hasGap = false
        var series: [String: [StatusEvent.Branch: [String: [Point]]]] = [:]

        convenience init(_ data: Snapshot) {
            self.init(snapshot: .init(data: data, listedAt: Date()), account: "", access: nil)
        }

        init(snapshot: ServiceSnapshot, account: String, access: String?, service: MercedesService? = nil, controls: VehicleControls? = nil) {
            self.snapshot = snapshot
            self.access = access
            self.account = account
            self.service = service
            if let service { imageCache = service.imageCache }
            self.controls = controls ?? VehicleControls()
            for (id, readings) in snapshot.data.statusByVehicle {
                savedKeys[id, default: [:]][.typed] = Set(readings.keys).subtracting(["fin_or_vin", "full_update"])
            }
            for (id, readings) in snapshot.data.vepByVehicle ?? [:] { savedKeys[id, default: [:]][.vep] = Set(readings.keys) }
            if let service { self.controls.connect(updates: service.updates, query: service.commandCapabilities) }
        }

        deinit { channel?.cancel() }

        func channelStatus(for id: String? = nil, includeReceipt: Bool = true) -> String? {
            if let channelError { return channelError }
            if hasGap { return tr("Secuencia incompleta · actualiza la conexión") }
            if receivedByChannel.contains(where: { (id == nil || $0.key == id) && !$0.value.isEmpty }) {
                return includeReceipt ? tr("Telemetría recibida") : nil
            }
            guard channel != nil else { return nil }
            return controls.connected ? tr("Canal abierto · Esperando telemetría") : tr("Conectando el canal…")
        }

        func close(keepActivity: Bool = false) {
            isCurrent = false
            channel?.cancel()
            service?.close()
            controls.close(keepActivity: keepActivity)
        }
    }

    @MainActor
    struct Account: Identifiable {
        let id: String
        var name: String
        let log: RequestLog
        var failure: String?
        fileprivate var connection: Connection?
        fileprivate var requestTask: Task<Garage, Error>?
        fileprivate var activeSession: Session?
        fileprivate var restoreHistory = false
        fileprivate var networkFailure = false

        var isConnecting: Bool { requestTask != nil }
        var isConnected: Bool { activeSession?.service != nil }
        var vehicles: [Vehicle] { activeSession?.data.garage.vehicles ?? [] }
        var channelError: String? { activeSession?.channelError }
        var channelStatus: String? { activeSession?.channelStatus() }
        var revision: UUID? { activeSession?.revision ?? connection?.sessionID }

        fileprivate func close() {
            requestTask?.cancel()
            activeSession?.close()
        }
    }

    @Published private(set) var accounts: [Account] = []
    @Published private(set) var source: Source = .empty
    @Published private(set) var garage = Snapshot.empty.garage
    private var local = Session(.empty)
    private var sources: [String: Session] = [:]
    private var alternatives: [String: [String]] = [:]
    private var identifiers: [String: [String]] = [:]
    private var preferencesByVehicle: [String: String] {
        didSet { defaults.set(preferencesByVehicle, forKey: "cuentaPorVehiculo") }
    }
    @Published private(set) var accessLog: RequestLog?
    private let localLog = RequestLog()

    var isConnecting: Bool { accounts.contains { $0.isConnecting } }
    var selectedAccount: Account? { account(for: selected ?? "") }
    private var current: Session { selected.flatMap { sources[$0] } ?? local }
    var session: UUID { current.revision }
    var controls: VehicleControls { current.controls }
    var channelStatus: String? { current.channelStatus(for: selected) }
    var cachedConsumption: Date? {
        guard let id = selected, !current.receivedConsumption.contains(id) else { return nil }
        return current.snapshot.consumptionDates[id]
    }
    var telemetryStatus: String? {
        guard source == .service, let id = selected else { return nil }
        var parts: [String] = []
        if current.service == nil {
            parts.append(selectedAccount?.failure == nil ? tr("Conectando…") : tr("Sin conexión"))
        }
        let receipt = current.snapshot.lastReceipt(id)
        if let receipt {
            if current.changes[id] == nil {
                parts.append(tr("Estado guardado"))
            } else if current.savedKeys[id]?.values.contains(where: { !$0.isEmpty }) == true {
                parts.append(tr("Incluye lecturas guardadas"))
            }
            if receipt.fromQuery { parts.append(tr("Estado parcial por consulta")) }
            if let measuredAt = receipt.measuredAt {
                parts.append(tr("Última medición ") + formattedDate(measuredAt))
            } else {
                parts.append(tr("Recibido ") + formattedDate(receipt.timestamp))
            }
        } else if current.service == nil {
            parts.append(tr("Garaje guardado el ") + formattedDate(current.snapshot.listedAt))
        }
        if let warning = current.queryWarnings[id] { parts.append(warning) }
        if let channel = current.channelStatus(for: id, includeReceipt: receipt?.fromQuery != false) {
            parts.append(channel)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    var log: RequestLog { selectedAccount?.log ?? accounts.first?.log ?? accessLog ?? localLog }

    // Show each vehicle once in the garage. Use the same session for the displayed
    // values, subsequent queries and vehicle controls.
    var data: Snapshot {
        if source != .service { return local.data }
        if accounts.count == 1, let activeSession = accounts.first?.activeSession { return activeSession.data }
        var result = Snapshot(version: 1, garage: garage, consumptionByVehicle: [:], statusByVehicle: [:])
        for (id, source) in sources {
            result.consumptionByVehicle[id] = source.data.consumptionByVehicle[id]
            result.statusByVehicle[id] = source.data.statusByVehicle[id]
            if let vep = source.data.vepByVehicle?[id] {
                if result.vepByVehicle == nil { result.vepByVehicle = [:] }
                result.vepByVehicle?[id] = vep
            }
        }
        return result
    }

    @Published var selected: String? {
        didSet {
            syncControls()
            guard let vehicle else { return }
            let keys = identifiers[vehicle.id] ?? vehicle.identifiers
            if !keys.allSatisfy(lastVehicle.contains) {
                defaults.set(keys, forKey: Self.lastVehicleKey)
            }
        }
    }
    @Published var warning: String?
    @Published private(set) var images: [String: [VehicleViewpoint: VehiclePhoto]] = [:]
    private var lastRotation: (id: String, views: [ShowroomView])?
    private var downloads: [String: [VehicleViewpoint: Task<Void, Never>]] = [:]
    @Published private(set) var consumptionErrors: [String: String] = [:]
    @Published private(set) var loadingConsumption: Set<String> = []
    private(set) var historyRevision = 0
    let telemetryHistory: TelemetryHistory
    @Published private(set) var historyError: String?
    private let directory: URL
    private let snapshots: SnapshotStore
    let defaults: UserDefaults
    private static let lastVehicleKey = "ultimoVehiculoSeleccionado"
    private var lastVehicle: [String] { defaults.stringArray(forKey: Self.lastVehicleKey) ?? [] }
    private let makeService: (Connection, RequestLog) throws -> MercedesService

    init(directory: URL? = nil, defaults: UserDefaults = .standard,
         makeService: @escaping (Connection, RequestLog) throws -> MercedesService = { MercedesService($0, log: $1) }) {
        self.makeService = makeService
        self.defaults = defaults
        self.preferencesByVehicle = defaults.dictionary(forKey: "cuentaPorVehiculo") as? [String: String] ?? [:]
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "Merche")
        self.snapshots = SnapshotStore(directory: self.directory)
        self.telemetryHistory = TelemetryHistory(directory: self.directory)
        if let name = defaults.string(forKey: "ultimaImportacion") {
            do {
                let snapshot = try Snapshot.read(Data(contentsOf: self.directory.appending(path: "garaje.json")))
                apply(snapshot, .file(name))
            } catch { warning = tr("No se pudo recuperar el garaje importado.") }
        }
    }

    var vehicle: Vehicle? { garage.vehicles.first { $0.id == selected } }

    func account(for vehicle: String) -> Account? {
        guard let id = sources[vehicle]?.account else { return nil }
        return accounts.first { $0.id == id }
    }

    func accounts(for vehicle: String) -> [Account] {
        accounts.filter { alternatives[vehicle]?.contains($0.id) == true }
    }

    // Store history under the VIN or FIN reported by the selected source for each vehicle.
    func historyKeys(for account: Account) -> [String: [String]] {
        var keys: [String: [String]] = [:]
        for car in account.vehicles {
            let group = identifiers.first { id, values in
                alternatives[id]?.contains(account.id) == true && values.contains(car.id)
            }
            keys[car.id] = group?.value ?? car.identifiers
        }
        return keys
    }

    func fetchDetails(_ account: Account, receive: (AccountSection) -> Void) async {
        func isCurrent() -> Bool {
            !Task.isCancelled && accounts.contains {
                $0.log === account.log && $0.revision == account.revision &&
                $0.connection?.sessionID == account.connection?.sessionID && !$0.isConnecting
            }
        }
        guard isCurrent(), let cfg = account.connection else { return }
        let data = await cfg.sessionData?()
        guard isCurrent() else { return }
        if let data { receive(.session(data)) }
        // The profile remains available even when the vehicle list fails to load.
        let client: MercedesService
        do {
            client = try account.activeSession?.service ?? makeService(cfg, account.log)
        } catch {
            receive(.error(.profile, error))
            return
        }
        defer { if !account.isConnected { client.close() } }
        await withTaskGroup(of: AccountSection?.self) { group in
            for resource in AccountResource.allCases {
                group.addTask {
                    do { return try await client.fetchAccountSection(resource, subject: data?.subject) }
                    catch { return .error(resource, error) }
                }
            }
            for await part in group {
                guard isCurrent() else { group.cancelAll(); return }
                if let part { receive(part) }
            }
        }
        // A request may have refreshed access while the details were loading.
        guard isCurrent(), let current = await cfg.sessionData?(), isCurrent() else { return }
        receive(.session(current))
        if data?.subject == nil, let subject = current.subject {
            do {
                if let part = try await client.fetchAccountSection(.openID, subject: subject), isCurrent() { receive(part) }
            } catch {
                if isCurrent() { receive(.error(.openID, error)) }
            }
        }
    }

    func selectAccount(_ id: String, for vehicle: String) {
        guard alternatives[vehicle]?.contains(id) == true else { return }
        for key in identifiers[vehicle] ?? [vehicle] { preferencesByVehicle[key] = id }
        rebuildGarage()
    }

    func series(vehicle: String, branch: StatusEvent.Branch, key: String) -> [Point] {
        (sources[vehicle] ?? local).series[vehicle]?[branch]?[key] ?? []
    }

    private func syncControls() {
        for source in accounts.compactMap(\.activeSession) {
            let destination = source === current ? selected : nil
            if source.controls.vehicle != destination { source.controls.selectVehicle(destination) }
        }
    }

    private func clear(_ id: String) {
        if let tasks = downloads.removeValue(forKey: id) {
            for task in tasks.values { task.cancel() }
        }
        images[id] = nil
        if lastRotation?.id == id { lastRotation = nil }
        loadingConsumption.remove(id)
        consumptionErrors[id] = nil
    }

    private func rebuildGarage() {
        let activeSessions = accounts.compactMap(\.activeSession)
        let vehiclesBySession = activeSessions.flatMap { session in session.data.garage.vehicles.map { (session, $0) } }
        var updatedSources: [String: Session] = [:]
        var cards: [Vehicle] = []
        alternatives = [:]
        identifiers = [:]
        for options in Garage.group(vehiclesBySession, details: { $0.1 }) {
            let keys = options.flatMap { $0.1.identifiers }
            let preferredAccount = keys.compactMap { preferencesByVehicle[$0] }.first
            guard let (source, details) = options.first(where: { $0.0.account == preferredAccount }) ?? options.first else { continue }
            identifiers[details.id] = Array(Set(keys)).sorted()
            alternatives[details.id] = options.map { $0.0.account }
            updatedSources[details.id] = source
            cards.append(details)
        }
        for (id, previous) in sources where updatedSources[id] !== previous { clear(id) }
        sources = updatedSources
        source = activeSessions.isEmpty ? .empty : .service
        let remember = lastVehicle
        garage = Garage(assignedVehicles: cards, fleets: nil)
        let previous = cards.first { identifiers[$0.id]?.contains(where: remember.contains) == true }
        // During parallel restoration, wait for the last vehicle list before replacing the saved selection.
        let waitFor = !remember.isEmpty && accounts.contains { $0.activeSession == nil && $0.failure == nil }
        selected = (previous ?? (waitFor ? nil : cards.first))?.id
    }

    private func apply(_ snapshot: Snapshot, _ source: Source) {
        for account in accounts { account.close() }
        for id in sources.keys { clear(id) }
        accounts = []
        sources = [:]
        alternatives = [:]
        identifiers = [:]
        accessLog = nil
        local = Session(snapshot)
        self.source = source
        garage = snapshot.garage
        let remembered = lastVehicle
        selected = (garage.vehicles.first { $0.identifiers.contains(where: remembered.contains) } ?? garage.vehicles.first)?.id
    }

    func signOut() {
        let ids = accounts.map(\.id)
        apply(.empty, .empty)
        warning = nil
        for id in ids { deleteSnapshot(id) }
        defaults.removeObject(forKey: "ultimaImportacion")
    }

    private func deleteSnapshot(_ id: String) {
        do { try snapshots.delete(account: id) }
        catch { warning = tr("No se pudo eliminar la copia local de la cuenta.") }
    }

    private func save(_ source: Session) {
        guard source.isCurrent, source.service != nil, let access = source.access else { return }
        snapshots.save(source.snapshot, account: source.account, access: access) { [weak self, weak source] in
            Task { @MainActor in
                guard source?.isCurrent == true else { return }
                self?.warning = tr("No se pudo guardar la última instantánea del garaje en este Mac.")
            }
        }
    }

    func removeAccount(_ id: String) {
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        let account = accounts.remove(at: i)
        account.close()
        deleteSnapshot(id)
        accessLog = nil
        preferencesByVehicle = preferencesByVehicle.filter { $0.value != id }
        defaults.removeObject(forKey: "alias.\(id)")
        rebuildGarage()
    }

    func newAccessLog() -> RequestLog {
        let log = RequestLog()
        accessLog = log
        return log
    }

    func prepareAccount(_ id: String, log: RequestLog = RequestLog(), restoreHistory: Bool = false) {
        guard !accounts.contains(where: { $0.id == id }) else { return }
        if log === accessLog { accessLog = nil }
        var number = 1
        while !isNameAvailable(tr("Cuenta %@", number), for: id) { number += 1 }
        let name = defaults.string(forKey: "alias.\(id)") ?? tr("Cuenta %@", number)
        defaults.set(name, forKey: "alias.\(id)")
        accounts.append(Account(id: id, name: name, log: log, restoreHistory: restoreHistory))
    }

    func isNameAvailable(_ name: String, for id: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !accounts.contains { $0.id != id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
    }

    func renameAccount(_ id: String, name: String) {
        guard isNameAvailable(name, for: id), let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts[i].name = trimmed
        defaults.set(trimmed, forKey: "alias.\(id)")
    }

    func accountFailure(_ id: String, message: String) {
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[i].failure = message
        rebuildGarage()
    }

    func importSnapshot(_ url: URL) throws {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 32 * 1024 * 1024 else { throw AppError.file }
        let raw = try Data(contentsOf: url)
        guard let snapshot = try? Snapshot.read(raw) else { throw AppError.file }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try raw.write(to: directory.appending(path: "garaje.json"), options: .atomic)
        defaults.set(url.lastPathComponent, forKey: "ultimaImportacion")
        apply(snapshot, .file(url.lastPathComponent))
    }

    func connect(_ cfg: Connection, account id: String = "Mercedes me") async throws {
        try Task.checkCancellation()
        prepareAccount(id)
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        let sameAccess = accounts[i].connection?.sessionID == cfg.sessionID
        accounts[i].requestTask?.cancel()
        accounts[i].requestTask = nil
        accounts[i].connection = cfg
        accounts[i].failure = nil
        accounts[i].networkFailure = false
        // The keychain keeps the same ID across token refreshes. A new sign-in must never
        // inherit another credential's data, even when the local aliases match.
        let access = ImageCache.digest(id + "\u{0}" + cfg.sessionID.uuidString)
        if !sameAccess {
            let previous = accounts[i].activeSession
            previous?.close()
            accounts[i].activeSession = nil
            do {
                if let snapshot = try snapshots.read(account: id, access: access) {
                    accounts[i].activeSession = Session(snapshot: snapshot, account: id, access: access)
                }
            } catch { warning = tr("No se pudo recuperar la copia local de %@.", accounts[i].name) }
            if previous != nil || accounts[i].activeSession != nil { rebuildGarage() }
        }
        let newService: MercedesService
        do {
            newService = try makeService(cfg, accounts[i].log)
            if !accounts[i].isConnected { accounts[i].activeSession?.imageCache = newService.imageCache }
        } catch {
            accounts[i].networkFailure = error is URLError
            accountFailure(id, message: MercedesSignIn.Step.garage.warning(error))
            throw error
        }
        let requestTask = Task { try await newService.garage() }
        accounts[i].requestTask = requestTask
        do {
            let listing = try await withTaskCancellationHandler {
                try await requestTask.value
            } onCancel: { requestTask.cancel() }
            try Task.checkCancellation()
            var initial = ServiceSnapshot(data: .init(version: 1, garage: listing, consumptionByVehicle: [:],
                                                         statusByVehicle: [:]), listedAt: Date())
            if let account = accounts.first(where: { $0.requestTask == requestTask }),
               account.restoreHistory, account.activeSession == nil {
                // Versions predating snapshots stored vehicle records only in SQLite.
                // With multiple accounts, require a preference identifying the source.
                let cars = listing.vehicles.filter { car in
                    let preferredAccount = car.identifiers.compactMap { preferencesByVehicle[$0] }.first
                    return preferredAccount.map { $0 == id } ?? (accounts.count == 1)
                }
                do { initial = try await telemetryHistory.mergeValues(initial, vehicles: cars) }
                catch is CancellationError { throw CancellationError() }
                catch { historyError = error.localizedDescription }
            }
            try Task.checkCancellation()
            guard let index = accounts.firstIndex(where: { $0.requestTask == requestTask }) else { throw CancellationError() }
            let previous = accounts[index].activeSession
            previous?.close(keepActivity: sameAccess)
            let activeSession = Session(snapshot: previous?.snapshot.updating(listing) ?? initial, account: id, access: access,
                                        service: newService, controls: previous?.controls)
            accounts[index].restoreHistory = false
            accounts[index].activeSession = activeSession
            accounts[index].requestTask = nil
            defaults.removeObject(forKey: "ultimaImportacion")
            rebuildGarage()
            save(activeSession)
            if cfg.events != nil { startChannel(activeSession, client: newService) }
        } catch {
            newService.close()
            guard let index = accounts.firstIndex(where: { $0.requestTask == requestTask }) else { throw CancellationError() }
            accounts[index].requestTask = nil
            if Task.isCancelled {
                if !accounts[index].isConnected { accountFailure(id, message: tr("Conexión cancelada.")) }
                throw CancellationError()
            }
            accounts[index].networkFailure = error is URLError
            accountFailure(id, message: MercedesSignIn.Step.garage.warning(error))
            throw error
        }
    }

    func refresh(account id: String? = nil) async {
        let pendingItems = accounts.filter { !$0.isConnecting && (id == nil || id == $0.id) }
        await withTaskGroup(of: Void.self) { group in
            for account in pendingItems {
                guard let cfg = account.connection else { continue }
                group.addTask { @MainActor in
                    guard self.accounts.contains(where: { $0.log === account.log }) else { return }
                    do { try await self.connect(cfg, account: account.id) }
                    catch is CancellationError {}
                    catch { self.warning = account.name + " · " + MercedesSignIn.Step.garage.warning(error) }
                }
            }
        }
    }

    // SwiftUI cancels this task when the vehicle or session changes. ContinuousClock
    // includes system sleep. Run just one overdue query when the Mac wakes.
    func monitorStatus(_ id: String, start: Duration = MercedesTiming.start,
                       waitFor: (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) }) async {
        guard let source = sources[id] else { return }
        if source.service == nil {
            // An offline garage restored from disk has no attribute service yet.
            // Once the vehicle list loads, the view starts a task for the new session.
            while !Task.isCancelled, selected == id, sources[id] === source {
                do { try await waitFor(.now + MercedesTiming.attributes) } catch { return }
                guard !Task.isCancelled, selected == id, sources[id] === source,
                      let account = account(for: id), let cfg = account.connection else { return }
                if account.networkFailure && !account.isConnecting { try? await connect(cfg, account: account.id) }
            }
            return
        }
        guard source.service?.allowsStatusQuery == true else { return }
        var next = ContinuousClock.now + start
        await loadInitialState(id, delay: start)
        while !Task.isCancelled, selected == id, sources[id] === source {
            next += MercedesTiming.attributes
            if next <= .now { next = .now + MercedesTiming.attributes }
            do { try await waitFor(next) } catch { return }
            guard !Task.isCancelled, selected == id, sources[id] === source else { return }
            await fetchStatus(id, in: source)
        }
    }

    func loadInitialState(_ id: String, delay: Duration = MercedesTiming.start) async {
        guard let source = sources[id], source.service?.allowsStatusQuery == true else { return }
        do { try await Task.sleep(for: delay) } catch { return }
        guard sources[id] === source, selected == id, !Task.isCancelled else { return }
        if source.changes[id] != nil, let last = source.snapshot.lastReceipt(id),
           Duration.seconds(-last.timestamp.timeIntervalSinceNow) < MercedesTiming.attributes { return }
        await fetchStatus(id, in: source)
    }

    // Apply the response only if the channel has left this vehicle unchanged while
    // the request was in flight. A later query must also preserve newer measurements.
    private func fetchStatus(_ id: String, in source: Session) async {
        guard let service = source.service, let car = vehicle, car.id == id else { return }
        let revision = source.changes[id]
        func pending() -> Bool {
            !Task.isCancelled && selected == id && sources[id] === source && source.changes[id] == revision
        }
        do {
            let change = try await service.initialState(car)
            guard pending() else { return }
            if let change {
                receive(.init(branch: .typed, sequence: nil, changes: [change]), in: source, at: Date(), fromQuery: true)
            } else {
                objectWillChange.send()
                source.queryWarnings[id] = tr("La consulta no devolvió atributos")
            }
        } catch {
            guard pending() else { return }
            objectWillChange.send()
            source.queryWarnings[id] = tr("No se pudo consultar el estado. ") + error.localizedDescription
        }
    }

    func loadConsumption(_ id: String) async {
        guard let source = sources[id], let service = source.service,
              !source.receivedConsumption.contains(id), !loadingConsumption.contains(id) else { return }
        loadingConsumption.insert(id)
        defer { if sources[id] === source { loadingConsumption.remove(id) } }
        do {
            let value = try await service.consumption(id)
            guard sources[id] === source, !Task.isCancelled else { return }
            guard value.electric != nil || value.liquid != nil else {
                consumptionErrors[id] = tr("La consulta no devolvió datos de consumo.")
                return
            }
            source.data.consumptionByVehicle[id] = value
            source.snapshot.consumptionDates[id] = Date()
            source.receivedConsumption.insert(id)
            consumptionErrors[id] = nil
            save(source)
        } catch {
            if sources[id] === source && !Task.isCancelled { consumptionErrors[id] = error.localizedDescription }
        }
    }

    private func headerKeys(_ id: String) -> [String] {
        (identifiers[id] ?? [id]).map { "anguloCabecera." + ImageCache.digest($0) }
    }

    func headerAngle(for id: String) -> Int? {
        for key in headerKeys(id) {
            if let degrees = defaults.object(forKey: key) as? Int, ShowroomView.angles.contains(degrees) { return degrees }
        }
        return nil
    }

    func saveAngle(_ degrees: Int, for id: String) {
        guard ShowroomView.angles.contains(degrees) else { return }
        for key in headerKeys(id) { defaults.set(degrees, forKey: key) }
    }

    func showroomViews(for id: String, onReceive: @MainActor ([ShowroomView]) -> Void = { _ in }) async throws -> [ShowroomView] {
        guard let source = sources[id] else { return [] }
        if let lastRotation, lastRotation.id == id { return lastRotation.views }
        guard let service = source.service else {
            guard let base = account(for: id)?.connection?.base,
                  let view = await source.imageCache.cachedCover(base: base, vehicle: id, preferredAngle: headerAngle(for: id)),
                  !Task.isCancelled, sources[id] === source else { return [] }
            return [view]
        }
        let views = try await service.showroomViews(for: id, preferredAngle: headerAngle(for: id)) { partialResults in
            try Task.checkCancellation()
            guard self.sources[id] === source else { throw CancellationError() }
            onReceive(partialResults)
        }
        try Task.checkCancellation()
        guard sources[id] === source else { throw CancellationError() }
        if !views.isEmpty { lastRotation = (id, views) }
        return views
    }

    func loadImage(_ view: VehicleViewpoint, for id: String) async {
        if let pending = downloads[id]?[view] {
            await pending.value
            return
        }
        guard let source = sources[id], images[id]?[view] == nil else { return }
        let task = Task {
            if view == .topView, let base = account(for: id)?.connection?.consumption,
               let saved = await source.imageCache.cachedTopView(base: base, vehicle: id) {
                guard sources[id] === source, !Task.isCancelled else { return }
                images[id, default: [:]][view] = saved
            }
            let photo = try? await source.service?.image(view, for: id)
            guard sources[id] === source, !Task.isCancelled else { return }
            downloads[id]?[view] = nil
            if let photo { images[id, default: [:]][view] = photo }
        }
        downloads[id, default: [:]][view] = task
        await task.value
    }

    private func startChannel(_ source: Session, client: MercedesService) {
        source.channel = Task { [weak self, weak source] in
            while !Task.isCancelled, source?.isCurrent == true {
                do {
                    try await client.listen(channel: { [weak self, weak source] channel in
                        guard let source, source.isCurrent else { return }
                        self?.objectWillChange.send()
                        if channel != nil {
                            source.attempts = 0
                            source.channelError = nil
                        }
                        source.controls.channel(channel)
                    }, pendingItems: { [weak source] in
                        guard let source, source.isCurrent else { return CommandProtobuf.block(21, Data()) }
                        return source.controls.pendingResponse()
                    }, result: { [weak source] response in
                        guard let source, source.isCurrent, let car = source.data.garage.vehicles.first(where: {
                            $0.identifiers.contains(response.vehicle)
                        }) else { return }
                        source.controls.receive(response, vehicle: car.id)
                    }) { [weak self, weak source] event in
                        guard let source else { return }
                        self?.receive(event, in: source, at: Date())
                    }
                    return
                } catch {
                    guard let source, source.isCurrent, !Task.isCancelled else { return }
                    self?.objectWillChange.send()
                    guard let delay = MercedesTiming.reconnectDelay(error, attempts: source.attempts) else {
                        source.channelError = tr("Canal interrumpido · ") + error.localizedDescription
                        return
                    }
                    source.attempts += 1
                    source.channelError = tr("Reconectando el canal · %@ de %@", source.attempts, MercedesTiming.retries)
                    source.sequences.removeAll()
                    source.hasGap = false
                    source.receivedByChannel.removeAll()
                    source.series.removeAll()
                    do { try await Task.sleep(for: delay) } catch { return }
                }
            }
        }
    }

    func receive(_ event: StatusEvent, account id: String? = nil, at timestamp: Date = Date()) {
        if let id {
            guard let source = accounts.first(where: { $0.id == id })?.activeSession else { return }
            receive(event, in: source, at: timestamp)
        } else {
            receive(event, in: current, at: timestamp)
        }
    }

    private func receive(_ event: StatusEvent, in source: Session, at timestamp: Date, fromQuery: Bool = false) {
        guard source === local || accounts.contains(where: { $0.activeSession === source }) else { return }
        objectWillChange.send()
        if let n = event.sequence {
            if let previous = source.sequences[event.branch] {
                guard n > previous else { return }
                if n - 1 != previous {
                    source.hasGap = true
                    for id in Array(source.series.keys) { source.series[id]?[event.branch] = nil }
                }
            }
            source.sequences[event.branch] = n
        }
        var batch: [HistoryEntry] = []
        var modified = false
        for receivedValue in event.changes {
            guard let vehicle = source.data.garage.vehicles.first(where: { $0.identifiers.contains(receivedValue.identifier) }) else { continue }
            let id = vehicle.id
            let previousItems = event.branch == .typed ? source.data.statusByVehicle[id] : source.data.vepByVehicle?[id]
            let change = receivedValue.excludingMeasurementsOlder(than: previousItems)
            guard change.full || !change.readings.isEmpty else { continue }
            modified = true
            if change.full {
                source.savedKeys[id]?[event.branch]?.formIntersection(receivedValue.readings.keys)
                let presentKeys = source.series[id]?[event.branch]?.filter { receivedValue.readings[$0.key] != nil }
                source.series[id]?[event.branch] = presentKeys
            }
            source.savedKeys[id]?[event.branch]?.subtract(change.readings.keys)
            var measuredAt: Date?
            for (key, value) in change.readings {
                let reading = Reading(value, key: key)
                if let date = reading.observedAt, date > (measuredAt ?? .distantPast) { measuredAt = date }
                let row = SignalRow(key: key, kind: Schema.catalog[key],
                                    branch: event.branch == .typed ? "Tipada" : "VEP", value: value)
                let number = row.enumValue == nil ? (reading.magnitude ?? value.number) : nil
                let sameUnit = previousItems?[key].map { Reading($0, key: key) }?.unit == reading.unit
                var points = sameUnit ? source.series[id]?[event.branch]?[key] ?? [] : []
                let segment = points.last?.segment ?? UUID()
                if sources[id] === source {
                    batch.append(.init(vehicle: id, name: vehicle.name, branch: event.branch == .typed ? "Tipada" : "VEP",
                                       key: key, unitSymbol: reading.unitSymbol, value: value,
                                       number: number?.isFinite == true ? number : nil, segment: segment))
                }
                guard let sample = number, sample.isFinite, row.received else {
                    source.series[id]?[event.branch]?[key] = nil
                    continue
                }
                if let lastValue = points.last, lastValue.timestamp >= timestamp { points.removeAll { $0.timestamp >= timestamp } }
                points.append(Point(timestamp: timestamp, value: sample, segment: segment))
                if points.count > 120 { points.removeFirst(points.count - 120) }
                source.series[id, default: [:]][event.branch, default: [:]][key] = points
            }
            var m = previousItems ?? [:]
            if change.full { m = m.filter { receivedValue.readings[$0.key] != nil } }
            m.merge(change.readings) { _, newValue in newValue }
            if event.branch == .typed {
                source.data.statusByVehicle[id] = m
            } else {
                if source.data.vepByVehicle == nil { source.data.vepByVehicle = [:] }
                source.data.vepByVehicle?[id] = m
            }
            if change.full || change.hasAttributes(in: event.branch) { source.changes[id, default: 0] += 1 }
            if change.hasAttributes(in: event.branch) {
                source.queryWarnings[id] = nil
                if !fromQuery { source.receivedByChannel[id, default: []].insert(event.branch) }
                source.snapshot.receipts[id, default: [:]][event.branch] = .init(
                    fromQuery: fromQuery, timestamp: timestamp, measuredAt: measuredAt)
            } else if change.full && !receivedValue.hasAttributes(in: event.branch) {
                source.snapshot.receipts[id]?[event.branch] = nil
                source.receivedByChannel[id]?.remove(event.branch)
            }
        }
        if modified { save(source) }
        if !batch.isEmpty { historyRevision += 1 }
        telemetryHistory.save(batch, at: timestamp) { [weak self] error in
            Task { @MainActor in self?.historyError = error.localizedDescription }
        }
    }
}
