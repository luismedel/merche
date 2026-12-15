#if canImport(SwiftUI)
import SwiftUI
#endif

struct VehicleCharge {
    enum ChargeState { case level, charging, pause, error }

    let percentage: Double
    let limit: Double?
    let status: ChargeState
    let description: String?

    init?(battery: SignalRow, rows: [SignalRow]) {
        guard battery.normalizedKey == "soc", battery.received, let percentage = battery.percentage else { return nil }
        self.percentage = percentage

        // Prefer the branch that supplies its own information for a shared key.
        func associated(_ key: String) -> SignalRow? {
            let candidates = rows.filter { $0.normalizedKey == key }
            guard let row = candidates.first(where: { $0.branch == battery.branch }) ?? candidates.first,
                  row.received, row.reading?.status == nil || row.reading?.status == "VALUE_SET" else { return nil }
            return row
        }

        limit = associated("maxsoc")?.percentage
        if let row = associated("chargingstatus") {
            let code = row.enumValue.flatMap { EnumValues.code($0.value, kind: $0.kind) }
            switch code {
            case "CHARGING", "FAST_CHARGING", "SLOW_CHARGING", "AC_CHARGING_ACTIVE", "DC_CHARGING_ACTIVE",
                 "CHARGING_AFTER_REACHING_TRIP_TARGET", "SLOW_CHARGING_AFTER_REACHING_TRIP_TARGET",
                 "FAST_CHARGING_AFTER_REACHING_TRIP_TARGET":
                status = .charging
            case "CHARGE_BREAK": status = .pause
            case "CHARGING_ERROR": status = .error
            default: status = .level
            }
            description = code == nil || code == "UNRECOGNIZED" || code == "UNKNOWN" ? nil : row.summary
        } else if case .bool(let isActive) = associated("chargingactive")?.content {
            status = isActive ? .charging : .level
            description = isActive ? tr("En carga") : tr("Sin cargar")
        } else {
            status = .level
            description = nil
        }
    }

    var detail: String {
        [description, limit.map { tr("Límite ") + formattedNumber($0) + " %" }].compactMap { $0 }.joined(separator: " · ")
    }

    var layer: ImageResource {
        switch status {
        case .charging: .batteryCharging
        case .error: .batteryError
        case .pause, .level: .batteryPaused
        }
    }
}

#if canImport(SwiftUI)
struct VehicleBattery: View {
    let charge: VehicleCharge

    var body: some View {
        // The battery layers measure 496 × 920. The ten cells span y=34 to y=628.
        Image(.batteryBase).resizable().aspectRatio(496.0 / 920, contentMode: .fit)
            .overlay {
                GeometryReader { area in
                    let scale = area.size.height / 920
                    if charge.percentage > 0 {
                        Image(charge.layer).resizable()
                            .mask(alignment: .bottom) {
                                Rectangle().frame(height: scale * (292 + 594 * charge.percentage / 100))
                            }
                    }
                    if let limit = charge.limit {
                        Image(.batteryLimit).resizable()
                            .offset(y: scale * (100 - limit) * 5.75)
                    }
                }
            }
            .accessibilityHidden(true)
    }
}
#endif
