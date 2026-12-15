#if canImport(SwiftUI)
import SwiftUI
#endif

struct LevelColor {
    let name: String
    let position: Int
    let total: Int
    let color: Color
    var text: String { tr("%@ · Nivel %@ de %@", name, position, total) }

    static func segments(for kind: String) -> [(code: String, color: Color)] {
        // The wire index identifies the color. Display colors from red to green.
        switch kind {
        case "BatteryHealthEnumAttribute$BatteryHealth", "VehicleHealthStatusEnumAttribute$VehicleHealthStatus":
            [("RED", .red), ("YELLOW", .yellow), ("GREEN", .green)]
        case "BatteryHealth":
            [("BATTERY_RED_STATE", .red), ("BATTERY_YELLOW_STATE", .yellow), ("BATTERY_GREEN_STATE", .green)]
        case "StarterBatteryStateEnumAttribute$StarterBatteryState":
            [("RED", .red), ("ORANGE", .orange), ("YELLOW", .yellow),
             ("GREENYELLOW", Color(red: 0.66, green: 0.80, blue: 0.19)), ("GREEN", .green)]
        default: []
        }
    }

    init?(code: String, kind: String) {
        let segments = Self.segments(for: kind)
        guard let index = segments.firstIndex(where: { $0.code == code }),
              let name = EnumValues.label(.string(code), kind: kind) else { return nil }
        self.name = name
        position = index + 1
        total = segments.count
        color = segments[index].color
    }
}

#if canImport(SwiftUI)
struct ColorLevelIndicator: View {
    let level: LevelColor

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(level.name).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(tr("%@ de %@", level.position, level.total)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .fixedSize()
            }
            HStack(spacing: 3) {
                ForEach(1...level.total, id: \.self) { segment in
                    Capsule().fill(segment <= level.position ? level.color : Color.secondary.opacity(0.25))
                        .frame(height: 5)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(level.text))
    }
}
#endif
