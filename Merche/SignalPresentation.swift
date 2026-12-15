import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

enum SignalNames {
    static func branchSuffix(_ branch: String) -> String? {
        branch == "Tipada" ? nil : branch
    }

    static func normalize(_ key: String) -> String {
        key.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static let names: [String: String] = {
        guard let url = Bundle.resources.url(forResource: "TelemetryNames", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return Dictionary(table.map { (normalize($0.key), $0.value) }, uniquingKeysWith: { current, _ in current })
    }()

    static func title(_ key: String, fallback: String = tr("Señal adicional")) -> String {
        if let name = names[normalize(key)] { return tr(name) }
        let separated = key.replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
        let words = separated.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !words.isEmpty else { return fallback }
        if words.count == 1, key == key.uppercased() || key.contains(where: \.isNumber) {
            return fallback
        }
        let text = words.map { word in
            word == word.uppercased() ? word : word.lowercased()
        }.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

struct DisplayState {
    enum Tone { case neutral, active, warning, alert }
    enum Icon {
        case system(String)
        case asset(ImageResource)

        #if canImport(SwiftUI)
        var image: Image {
            switch self {
            case .system(let name): Image(systemName: name)
            case .asset(let resource): Image(resource)
            }
        }
        #endif
    }

    let text: String
    let icon: Icon
    let tone: Tone
    var levelColor: LevelColor? = nil
}

extension Signal {
    var pictogram: ImageResource {
        switch self {
        case .battery: .chargeStatus
        case .fuel: .fuelPump
        case .electricRange, .fuelRange: .drivingRange
        case .odometer: .odometer
        case .frontLeft, .frontRight, .rearLeft, .rearRight: .tirePressure
        }
    }
}

extension SignalRow {
    var normalizedKey: String { SignalNames.normalize(key) }

    var bodyPart: BodyPart? { BodyPart(key: normalizedKey) }

    var pictogram: ImageResource? {
        switch normalizedKey {
        case "warningbrakefluid": .brakeFluid
        case "warningbrakeliningwear": .brakeWear
        case "warningcoolantlevellow": .coolant
        case "warningwashwater": .washerFluid
        case "warningenginelight", "enginestate": .engine
        case "parkbrakestatus": .parkingBrake
        case "theftalarmactive": .carAlarm
        case "precondactive", "precondstate": .climateControlButton
        case "chargingactive", "chargingstatus", "maxsoc", "targetsoc": .chargeStatus
        case "chargingpower": .chargingEnergy
        case "chargingtimer", "chargingscheduleactive": .chargingSchedule
        case "chargecoupleracstatus", "chargecouplerdcstatus": .chargingCable
        case "electricconsumptionstart", "electricconsumptionreset": .electricConsumption
        case "liquidconsumptionstart", "liquidconsumptionreset": .overallConsumption
        case "averagespeedstart", "averagespeedreset": .speed
        case "driventimestart", "driventimereset": .tripTime
        case "driventimezestart", "driventimezereset": .electricDriveTime
        case "plugtype", "connectortype", "chargingplugtype":
            switch content?.text?.uppercased() {
            case "CCS", "CCS2", "CCS_2": .ccsConnector
            case "TYPE2", "TYPE_2": .typeTwoConnector
            default: nil
            }
        default: Signal(rawValue: normalizedKey)?.pictogram
        }
    }

    var percentage: Double? {
        guard let reading, reading.unitSymbol == "%",
              let n = reading.magnitude, (0...100).contains(n) else { return nil }
        return n
    }

    var displayState: DisplayState? {
        guard let reading, let content else { return nil }
        if let status = reading.status, status != "VALUE_SET" {
            return DisplayState(text: reading.text, icon: .system("minus.circle"), tone: .neutral)
        }
        let key = normalizedKey
        if let item = BodyPart(key: key) { return item.status(of: self, content: content) }
        let enumValue = self.enumValue
        let code = enumValue.flatMap { EnumValues.code($0.value, kind: $0.kind) }
        if let kind = enumValue?.kind, let code, let level = LevelColor(code: code, kind: kind), received {
            let icon: ImageResource = key == "vehiclehealthstatus" ? .vehicleHealth
                : (key == "starterbatterystate" ? .starterBattery : .batteryHealth)
            return .init(text: level.text, icon: .asset(icon), tone: .neutral, levelColor: level)
        }
        switch code.map(JSONValue.string) ?? content {
        case .bool(let active):
            if key.hasPrefix("warning") {
                let icon = pictogram.map(DisplayState.Icon.asset) ?? .system(active ? "exclamationmark.triangle.fill" : "checkmark.circle")
                return .init(text: active ? tr("Aviso activo") : tr("Sin aviso"), icon: icon,
                             tone: active ? .warning : .active)
            }
            let icon = pictogram.map(DisplayState.Icon.asset) ?? .system(active ? "checkmark.circle.fill" : "circle")
            return .init(text: active ? tr("Sí") : tr("No"), icon: icon, tone: .neutral)
        case .string(let code):
            switch code {
            case "CLOSED", "COMPLETELY_CLOSED", "ALL_DOORS_CLOSED", "OPEN", "COMPLETELY_OPENED", "COMPLETELY_OPEN", "ANY_DOOR_OPEN":
                guard key.contains("window") || key.contains("door") || key.contains("decklid")
                        || key.contains("hood") || key.contains("roof") || key.contains("flap") else { return nil }
                let closed = ["CLOSED", "COMPLETELY_CLOSED", "ALL_DOORS_CLOSED"].contains(code)
                let text = ["CLOSED": tr("Cierre"), "OPEN": tr("Apertura"), "COMPLETELY_CLOSED": tr("Cierre completo"),
                            "COMPLETELY_OPENED": tr("Apertura completa"), "COMPLETELY_OPEN": tr("Apertura completa")][code] ?? code
                return .init(text: text, icon: .system(key.contains("window") ? "car.window.right" : "car.side"),
                             tone: closed ? .active : .neutral)
            case "RUNNING" where key.contains("window"):
                return .init(text: tr("En movimiento"), icon: .system("car.window.right"), tone: .neutral)
            case "RUNNING", "NOT_RUNNING":
                guard key == "enginestate" else { return nil }
                return .init(text: code == "RUNNING" ? tr("En marcha") : tr("Parado"), icon: .asset(.engine), tone: .neutral)
            case "ENGAGED", "NOT_ENGAGED":
                guard key == "parkbrakestatus" else { return nil }
                return .init(text: code == "ENGAGED" ? tr("Accionado") : tr("Liberado"), icon: .asset(.parkingBrake), tone: .neutral)
            case "LOCKED", "UNLOCKED", "VEHICLE_UNLOCKED", "VEHICLE_EXTERNAL_LOCKED", "VEHICLE_INTERNAL_LOCKED":
                let text = ["LOCKED": tr("Bloqueado"), "UNLOCKED": tr("Desbloqueado"), "VEHICLE_UNLOCKED": tr("Desbloqueado"),
                            "VEHICLE_EXTERNAL_LOCKED": tr("Bloqueado desde fuera"), "VEHICLE_INTERNAL_LOCKED": tr("Bloqueado desde dentro")]
                return .init(text: text[code] ?? code, icon: .system(code.contains("UNLOCKED") ? "lock.open" : "lock.fill"), tone: .neutral)
            case "CHARGING", "FAST_CHARGING", "SLOW_CHARGING", "NO_CHARGING", "CHARGE_BREAK", "END_OF_CHARGE", "CHARGING_ERROR":
                let text = ["CHARGING": tr("En carga"), "FAST_CHARGING": tr("Carga rápida"), "SLOW_CHARGING": tr("Carga lenta"),
                            "NO_CHARGING": tr("Sin cargar"), "CHARGE_BREAK": tr("En pausa"), "END_OF_CHARGE": tr("Carga finalizada"),
                            "CHARGING_ERROR": tr("Error de carga")]
                return .init(text: text[code] ?? code, icon: .asset(.chargeStatus), tone: code == "CHARGING_ERROR" ? .warning : .neutral)
            default: return nil
            }
        default: return nil
        }
    }
}

struct SignalComparison: Identifiable {
    private let titleKey: String
    private let originalUnit: String
    let rows: [SignalRow]
    var id: String { titleKey + "/" + originalUnit }
    var title: String { tr(titleKey) }
    var unitSymbol: String { MeasurementUnit.label(originalUnit) }

    static func create(_ receivedItems: [SignalRow]) -> [Self] {
        let families: [(String, [String])] = [
            ("Carga de la batería", ["soc", "target_soc", "min_soc", "max_soc"]),
            ("Autonomías", ["rangeelectric", "rangeliquid", "overall_range", "gas_tank_range", "range_electric_wltp", "maxrange"]),
            ("Distancias de viaje", ["distance_start", "distance_reset", "distance_electrical_start", "distance_electrical_reset",
                                    "distance_gas_start", "distance_gas_reset", "distance_z_e_start", "distance_z_e_reset"]),
            ("Velocidades medias", ["average_speed_start", "average_speed_reset"]),
            ("Consumo eléctrico", ["electricconsumptionstart", "electricconsumptionreset"]),
            ("Consumo de combustible", ["liquidconsumptionstart", "liquidconsumptionreset"])
        ]
        return families.flatMap { title, keys -> [Self] in
            let order = Dictionary(uniqueKeysWithValues: keys.enumerated().map { (SignalNames.normalize($0.element), $0.offset) })
            let candidates = receivedItems.filter { row in
                guard order[row.normalizedKey] != nil, let reading = row.reading,
                      let value = reading.magnitude, value.isFinite, value >= 0,
                      let unitSymbol = reading.unit, !unitSymbol.hasPrefix("Unidad ")
                else { return false }
                return title != "Carga de la batería" || row.percentage != nil
            }
            let byUnit = Dictionary(grouping: candidates) { $0.reading?.unitSymbol ?? "" }
            return byUnit.keys.sorted().compactMap { unitSymbol in
                guard let rows = byUnit[unitSymbol], Set(rows.map(\.normalizedKey)).count >= 2 else { return nil }
                let sortedItems = rows.sorted {
                    if $0.normalizedKey == $1.normalizedKey { return $0.id < $1.id }
                    return order[$0.normalizedKey, default: 0] < order[$1.normalizedKey, default: 0]
                }
                return Self(titleKey: title, originalUnit: unitSymbol, rows: sortedItems)
            }
        }
    }
}
