#if canImport(SwiftUI)
import SwiftUI
#endif

enum BodyPart: Int {
    case carWindows, roof, doors, lockState, hood, trunk, softTop, fuelFlap, chargingFlap
    case carWindow, door, doorLock

    init?(key: String) {
        switch key {
        case "windowstatusoverall": self = .carWindows
        case "windowstatusfrontleft", "windowstatusfrontright", "windowstatusrearleft", "windowstatusrearright",
             "flipwindowstatus": self = .carWindow
        case "sunroofstatus": self = .roof
        case "doorstatusoverall": self = .doors
        case "doorstatusfrontleft", "doorstatusfrontright", "doorstatusrearleft", "doorstatusrearright": self = .door
        case "doorlockstatusvehicle": self = .lockState
        case "doorlockstatusfrontleft", "doorlockstatusfrontright", "doorlockstatusrearleft", "doorlockstatusrearright",
             "doorlockstatusdecklid", "doorlockstatusgas": self = .doorLock
        case "enginehoodstatus": self = .hood
        case "decklidstatus": self = .trunk
        case "rooftopstatus": self = .softTop
        case "doorstatusgas": self = .fuelFlap
        case "chargeflapacstatus", "chargeflapdcstatus": self = .chargingFlap
        default: return nil
        }
    }

    func status(of row: SignalRow, content: JSONValue) -> DisplayState {
        let fields = row.value?.object
        if content == .null || fields?["nil_value"] != nil || fields?["nilValue"] != nil {
            return .init(text: tr("Sin lectura"), icon: .system("minus.circle"), tone: .neutral)
        }
        if fields?["unsupported_value"] != nil || fields?["unsupportedValue"] != nil {
            return .init(text: tr("Valor no compatible"), icon: .system("questionmark.circle"), tone: .neutral)
        }
        let displayed = row.reading?.displayValue
        let code = row.enumValue.flatMap { EnumValues.code($0.value, kind: $0.kind) } ?? content.text
        if let code = code ?? displayed, let status = parse(code.uppercased()) { return status }
        let text: String
        switch content {
        case .map, .array, .null: text = displayed ?? tr("Sin lectura")
        case .int(let n): text = displayed ?? tr("Código %@", n)
        default: text = displayed ?? content.summary
        }
        return .init(text: text, icon: .system("questionmark.circle"), tone: .neutral)
    }

    private func parse(_ code: String) -> DisplayState? {
        func illustration(_ text: String, _ resource: ImageResource, _ tone: DisplayState.Tone) -> DisplayState {
            .init(text: text, icon: .asset(resource), tone: tone)
        }
        switch (self, code) {
        case (.carWindow, "CLOSED"), (.carWindow, "COMPLETELY_CLOSED"), (.carWindows, "CLOSED"), (.carWindows, "COMPLETELY_CLOSED"):
            return illustration(self == .carWindows ? tr("Cerradas") : tr("Cerrada"), .closedWindow, .active)
        case (.carWindows, "OPEN"): return illustration(tr("Apertura detectada"), .openWindow, .warning)
        case (.carWindows, "COMPLETELY_OPEN"), (.carWindows, "COMPLETELY_OPENED"): return illustration(tr("Abiertas del todo"), .openWindow, .warning)
        case (.carWindow, "OPEN"), (.carWindow, "COMPLETELY_OPEN"), (.carWindow, "COMPLETELY_OPENED"): return illustration(tr("Abierta"), .openWindow, .warning)
        case (.carWindow, "INTERMEDIATE"): return illustration(tr("Entreabierta"), .partiallyOpenWindow, .warning)
        case (.carWindow, "AIRING_POSITION"), (.carWindows, "AIRING"):
            return illustration(tr("En ventilación"), .windowVentilation, .warning)
        case (.carWindow, "INTERMEDIATE_AIRING_POSITION"):
            return illustration(tr("Ventilación parcial"), .windowVentilation, .warning)
        case (.carWindow, "RUNNING"), (.carWindows, "RUNNING"):
            return .init(text: tr("En movimiento"), icon: .system("arrow.up.arrow.down"), tone: .neutral)

        case (.roof, "CLOSED"), (.roof, "COMPLETELY_CLOSED"): return illustration(tr("Cerrado"), .sunroof, .active)
        case (.roof, "OPEN"): return illustration(tr("Abierto"), .sunroof, .warning)
        case (.roof, "COMPLETE_OPEN"), (.roof, "COMPLETELY_OPEN"), (.roof, "COMPLETELY_OPENED"): return illustration(tr("Abierto del todo"), .sunroof, .warning)
        case (.roof, "LIFTING_OPEN"): return illustration(tr("Elevado"), .roofVentilation, .warning)
        case (.roof, "LIFTING_INTERMEDIATE_POSITION"): return illustration(tr("Parcialmente elevado"), .roofVentilation, .warning)
        case (.roof, "SLIDING_INTERMEDIATE_POSITION"): return illustration(tr("Parcialmente deslizado"), .sunroof, .warning)
        case (.roof, "SUNROOF_INTERMEDIATE_POSITION"): return illustration(tr("En posición intermedia"), .sunroof, .warning)
        case (.roof, "ANTI_BOOMING_POSITION"): return illustration(tr("En posición antirruido"), .sunroof, .warning)
        case (.roof, "LIFTING_ANTI_BOOMING"): return illustration(tr("Elevado en posición antirruido"), .roofVentilation, .warning)
        case (.roof, "SUNROOF_OPENING"): return illustration(tr("Abriéndose"), .sunroof, .neutral)
        case (.roof, "SUNROOF_CLOSING"): return illustration(tr("Cerrándose"), .sunroof, .neutral)
        case (.roof, "LIFTING_OPENING"): return illustration(tr("Elevándose"), .roofVentilation, .neutral)
        case (.roof, "LIFTING_CLOSING"): return illustration(tr("Bajando"), .roofVentilation, .neutral)
        case (.roof, "RUNNING"): return illustration(tr("En movimiento"), .sunroof, .neutral)

        case (.doors, "ALL_DOORS_CLOSED"), (.doors, "CLOSED"): return illustration(tr("Todas cerradas"), .carBody, .active)
        case (.doors, "ANY_DOOR_OPEN"), (.doors, "OPEN"): return illustration(tr("Alguna abierta"), .carBody, .warning)
        case (.door, "OPEN"): return illustration(tr("Abierta"), .carBody, .warning)
        case (.door, "CLOSED"), (.chargingFlap, "CLOSED"), (.fuelFlap, "CLOSED"):
            return illustration(tr("Cerrada"), .carBody, .active)
        case (.hood, "CLOSED"), (.trunk, "CLOSED"): return illustration(tr("Cerrado"), .carBody, .active)
        case (.hood, "OPEN"): return illustration(tr("Abierto"), .openHood, .warning)
        case (.trunk, "OPEN"): return illustration(tr("Abierto"), .openTrunk, .warning)
        case (.softTop, "OPEN_AND_LOCKED"): return illustration(tr("Abierta y enclavada"), .openSoftTop, .warning)
        case (.softTop, "CLOSED_AND_LOCKED"): return illustration(tr("Cerrada y enclavada"), .carBody, .active)
        case (.softTop, "UNLOCKED"): return illustration(tr("Desenclavada"), .unlocked, .warning)
        case (.chargingFlap, "OPEN"): return illustration(tr("Abierta"), .openChargingFlap, .warning)
        case (.chargingFlap, "FLAP_PRESSED"): return illustration(tr("Pulsada"), .carBody, .neutral)
        case (.fuelFlap, "OPEN"): return illustration(tr("Abierta"), .openFuelFlap, .warning)
        case (.fuelFlap, "ERROR"): return .init(text: tr("Error"), icon: .system("exclamationmark.triangle"), tone: .alert)
        case (.lockState, "VEHICLE_INTERNAL_LOCKED"): return illustration(tr("Bloqueado desde dentro"), .locked, .active)
        case (.lockState, "VEHICLE_EXTERNAL_LOCKED"): return illustration(tr("Bloqueado desde fuera"), .locked, .active)
        case (.lockState, "VEHICLE_SELECTIVE_UNLOCKED"): return illustration(tr("Desbloqueo selectivo"), .unlocked, .warning)
        case (.doorLock, "LOCKED"), (.lockState, "LOCKED"): return illustration(tr("Bloqueado"), .locked, .active)
        case (.doorLock, "UNLOCKED"), (.lockState, "UNLOCKED"), (.lockState, "VEHICLE_UNLOCKED"):
            return illustration(tr("Desbloqueado"), .unlocked, .warning)
        case (_, "UNRECOGNIZED"), (_, "UNKNOWN"):
            return .init(text: tr("Estado desconocido"), icon: .system("questionmark.circle"), tone: .neutral)
        default: return nil
        }
    }
}
