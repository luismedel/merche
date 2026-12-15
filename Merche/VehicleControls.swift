import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

struct CommandResult {
    let vehicle: String
    let request: UUID
    let status: UInt64
    let timestamp: UInt64?
    var process: UInt64? = nil
    var kind: UInt64? = nil
    var lockoutSeconds: UInt64? = nil
}

@MainActor
final class VehicleControls: ObservableObject {
    // A response may arrive during a language change or before submission finishes.
    enum SubmissionStatus: Equatable {
        case checking, sending, sent, received, pinValidated, confirmed
        case cancelled, unsent(String), unconfirmed, failed, lockout(UInt64)

        var text: String {
            switch self {
            case .checking: tr("Comprobando disponibilidad…")
            case .sending: tr("Enviando…")
            case .sent: tr("Enviada · esperando respuesta del servicio")
            case .received: tr("Recibida por el servicio · esperando al vehículo")
            case .pinValidated: tr("PIN validado · esperando al vehículo")
            case .confirmed: tr("Ejecución confirmada")
            case .cancelled: tr("Cancelada antes del envío")
            case .unsent(let error): tr("Sin enviar · ") + error
            case .unconfirmed: tr("Sin confirmación del vehículo")
            case .failed: tr("Mercedes me indica que la orden falló")
            case .lockout(let seconds): tr("Orden rechazada · Mercedes me indica un bloqueo de %@ s", seconds)
            }
        }
    }

    struct Activity {
        let request: UUID
        let control: CommandDefinition
        let animations: [CommandAnimation]
        var name: String { control.title }
        var status: SubmissionStatus
        var text: String { status.text }
        var pending: Bool
        var isFinal = false
        var transmitted = false
        var process: UInt64?
        var kind: UInt64?
        var serverTime: UInt64?
        var uncertain: Bool { transmitted && !pending && !isFinal }
    }

    @Published private(set) var availableCommands: [String: CommandCapability] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var failure: String?
    @Published private(set) var queried = false
    @Published private(set) var connected = false
    @Published private(set) var activity: [String: Activity] = [:]
    private(set) var vehicle: String?
    private(set) var revision = UUID()
    private var query = UUID()
    private var fetchCapabilities: ((String) async throws -> CommandCapabilities)?
    typealias Submission = @MainActor (Data) async throws -> Void
    private var transmit: Submission?
    private var delays: [String: Task<Void, Never>] = [:]

    private var fetchUpdates: ((String) async throws -> VehicleUpdates)?

    func connect(
        updates: ((String) async throws -> VehicleUpdates)? = nil,
        query: @escaping (String) async throws -> CommandCapabilities
    ) {
        fetchUpdates = updates
        fetchCapabilities = query
    }

    func updates(vehicle id: String, revision expected: UUID, control: String) async throws -> [VehicleUpdates
        .Option]
    {
        guard id == vehicle, revision == expected, availableCommands[control] != nil, let fetchUpdates
        else { throw CommandError.unavailable }
        let response = try await fetchUpdates(id)
        try Task.checkCancellation()
        guard id == vehicle, revision == expected, availableCommands[control] != nil else { throw CancellationError() }
        return response.options(for: control)
    }

    func channel(_ send: Submission?) {
        transmit = send
        connected = send != nil
        if send == nil {
            for id in Array(activity.keys) where activity[id]?.pending == true {
                if activity[id]?.transmitted == true {
                    unconfirmed(id)
                } else {
                    finishLocally(id, .cancelled)
                }
            }
        }
    }

    func close(keepActivity: Bool = false) {
        fetchCapabilities = nil
        fetchUpdates = nil
        channel(nil)
        if !keepActivity { activity = [:] }
        selectVehicle(nil)
    }

    func selectVehicle(_ id: String?) {
        revision = UUID()
        query = UUID()
        vehicle = id
        availableCommands = [:]
        failure = nil
        queried = false
        isLoading = false
    }

    func load(_ id: String, force: Bool = false) async {
        guard id == vehicle, let fetchCapabilities, !isLoading, force || !queried else { return }
        let attempt = UUID()
        query = attempt
        isLoading = true
        failure = nil
        availableCommands = [:]
        defer { if query == attempt { isLoading = false } }
        do {
            let response = try await fetchCapabilities(id)
            try Task.checkCancellation()
            guard query == attempt else { return }
            availableCommands = response.availableCommands
            queried = true
        } catch {
            guard query == attempt, !Task.isCancelled else { return }
            queried = true
            failure = error.localizedDescription
        }
    }

    func recheck(_ control: CommandDefinition, capability: CommandCapability, vehicle id: String, revision expected: UUID) async throws
    {
        guard id == vehicle, revision == expected, let fetchCapabilities, availableCommands[control.id] == capability else {
            throw CommandError.unavailable
        }
        let attempt = UUID()
        query = attempt
        do {
            let response = try await fetchCapabilities(id)
            try Task.checkCancellation()
            guard query == attempt, revision == expected else { throw CancellationError() }
            isLoading = false
            queried = true
            failure = nil
            availableCommands = response.availableCommands
        } catch {
            if query == attempt && revision == expected {
                isLoading = false
                availableCommands = [:]
                queried = true
                failure = error.localizedDescription
            }
            throw error
        }
        guard availableCommands[control.id] == capability else { throw CommandError.unavailable }
    }

    func send(
        _ control: CommandDefinition, capability: CommandCapability, rows: [[String: String]], vehicle id: String,
        revision expected: UUID, pin: String? = nil
    ) async {
        guard id == vehicle, revision == expected, availableCommands[control.id] == capability,
            let contract = CommandContract.contracts[control.id], activity[id]?.pending != true
        else { return }
        let request = UUID()
        let newActivity = Activity(
            request: request, control: control, animations: control.animations(signaling: rows.first?["SIGPOS_TYPE"]),
            status: .checking, pending: true)
        activity[id] = newActivity
        var submitted = false
        do {
            guard connected else { throw CommandError.channel }
            guard contract.supportsPIN(pin) else { throw CommandError.pin }
            try await recheck(control, capability: capability, vehicle: id, revision: expected)
            guard id == vehicle, revision == expected, activity[id]?.request == request else { throw CancellationError() }
            try Task.checkCancellation()
            guard let transmit, activity[id]?.pending == true else { throw CommandError.channel }
            let data = try contract.message(vehicle: id, request: request, rows: rows, capability: capability, pin: pin)
            activity[id]?.status = .sending
            submitted = true
            activity[id]?.transmitted = true
            delays[id]?.cancel()
            delays[id] = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                if self?.activity[id]?.request == request, self?.activity[id]?.pending == true {
                    self?.unconfirmed(id)
                }
            }
            try await transmit(data)
            if activity[id]?.request == request, activity[id]?.status == .sending {
                activity[id]?.status = .sent
            }
        } catch {
            guard activity[id]?.request == request, activity[id]?.isFinal != true else { return }
            if submitted {
                unconfirmed(id)
            } else {
                finishLocally(id, .unsent(error.localizedDescription))
            }
        }
    }

    private func finishLocally(_ id: String, _ status: SubmissionStatus) {
        activity[id]?.status = status
        activity[id]?.pending = false
        activity[id]?.isFinal = true
    }

    private func unconfirmed(_ id: String) {
        delays.removeValue(forKey: id)?.cancel()
        activity[id]?.status = .unconfirmed
        activity[id]?.pending = false
    }

    func pendingResponse() -> Data {
        var entries = Data()
        for (vin, a) in activity where a.transmitted && !a.isFinal {
            guard let process = a.process, let kind = a.kind else { continue }
            let log =
                CommandProtobuf.block(1, Data(vin.utf8)) + CommandProtobuf.integer(2, process)
                + CommandProtobuf.block(3, Data(a.request.uuidString.utf8)) + CommandProtobuf.integer(4, kind)
            entries += CommandProtobuf.block(1, log)
        }
        // Reply to a status request without resending the command.
        return CommandProtobuf.block(21, entries)
    }

    func receive(_ response: CommandResult, vehicle id: String) {
        guard var a = activity[id], a.transmitted, a.request == response.request, !a.isFinal else { return }
        if let previousValue = a.serverTime, let date = response.timestamp, date < previousValue { return }
        switch response.status {
        case 5:
            a.status = .confirmed
            a.isFinal = true
        case 6:
            if let seconds = response.lockoutSeconds, seconds > 0 {
                a.status = .lockout(seconds)
            } else {
                a.status = .failed
            }
            a.isFinal = true
        case 8: if a.pending { a.status = .pinValidated }
        case 1...4, 7, 9...12: if a.pending { a.status = .received }
        default: return
        }
        if a.isFinal {
            a.pending = false
            delays.removeValue(forKey: id)?.cancel()
        }
        a.process = response.process ?? a.process
        a.kind = response.kind ?? a.kind
        a.serverTime = response.timestamp ?? a.serverTime
        activity[id] = a
    }
}
