import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

struct SignalRow: Identifiable {
    let key: String
    let kind: String?
    let branch: String
    let value: JSONValue?
    var id: String { branch + "/" + key }
    var branchSuffix: String? { SignalNames.branchSuffix(branch) }
    var title: String { SignalNames.title(key) }
    var titleWithBranch: String { [title, branchSuffix].compactMap { $0 }.joined(separator: " · ") }
    var reading: Reading? { value.map { Reading($0, key: key) } }

    private static let missingReadingFlags: Set<String> = [
        "NO RECIBIDA", "NO RECIBIDO", "SIN RECIBIR", "SIN LECTURA", "NO DISPONIBLE", "NOT RECEIVED", "NOT_RECEIVED", "VALUE_NOT_RECEIVED"
    ]
    private static func indicatesAbsence(_ text: String?) -> Bool {
        guard let text else { return false }
        return missingReadingFlags.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    var received: Bool {
        guard let value, value != .null else { return false }
        guard let fields = value.object else { return !Self.indicatesAbsence(value.text) }
        let status = Reading.status(in: fields)
        if status == "VALUE_NOT_SET" || status == "NOT_AVAILABLE" || Self.indicatesAbsence(status) { return false }
        let displayed = (fields["display_value"] ?? fields["displayValue"])?.text
        let content = self.content
        if Self.indicatesAbsence(displayed) || Self.indicatesAbsence(content?.text) { return false }
        // Even an unknown diagnostic status carries information.
        if let status, status != "VALUE_SET" { return true }
        if branch == "VEP", fields["nil_value"] != nil || fields["nilValue"] != nil { return false }
        if content == .null { return false }
        if let displayed, !displayed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        guard branch == "VEP" || kind != nil else { return true }
        return fields.keys.contains { key in
            switch key {
            case "metadata", "status", "unit", "observedAt", "timestamp", "timestamp_in_ms", "timestampInMs",
                 "changed", "display_value", "displayValue": return false
            default: return !key.hasSuffix("_unit") && !key.hasSuffix("Unit")
            }
        }
    }

    var summary: String {
        guard let value, let reading else { return tr("Sin recibir") }
        if let status = reading.status, status != "VALUE_SET" { return reading.text }
        if let timeText { return timeText }
        if let status = displayState { return status.text }
        if let enumValue {
            return EnumValues.label(enumValue.value, kind: enumValue.kind)
                ?? reading.displayValue ?? enumValue.value.summary
        }
        if let payload, case let .array(array) = payload.value, !array.isEmpty,
           let kind = EnumValues.item(of: payload.kind), EnumValues.isEnum(kind) {
            let names = array.prefix(3).map { EnumValues.label($0, kind: kind) ?? $0.summary }
            return names.joined(separator: " · ") + (array.count > 3 ? tr(" (y %@ más)", array.count - 3) : "")
        }
        if let duration = reading.durationText { return duration }
        if reading.magnitude != nil { return reading.text }
        return reading.serviceText(content: content) ?? content?.summary ?? value.summary
    }
    enum Selection { case receivedItems, presentKeys, catalog }

    static func create(typedReadings: [String: JSONValue], vep: [String: JSONValue], selection: Selection) -> [Self] {
        let keys = selection == .catalog ? Set(Schema.catalog.keys).union(typedReadings.keys) : Set(typedReadings.keys)
        let rows = keys.map { Self(key: $0, kind: Schema.catalog[$0], branch: "Tipada", value: typedReadings[$0]) }
            + vep.map { Self(key: $0.key, kind: "VehicleAttributeStatus", branch: "VEP", value: $0.value) }
        let selectedItems = selection == .receivedItems ? rows.filter(\.received) : rows
        return selectedItems.sorted {
            if ($0.value != nil) != ($1.value != nil) { return $0.value != nil }
            if $0.key == $1.key { return $0.branch < $1.branch }
            return $0.key.localizedStandardCompare($1.key) == .orderedAscending
        }
    }
}

#if canImport(SwiftUI)
struct SignalExplorer: View {
    let v: Vehicle
    @EnvironmentObject var store: GarageStore
    @State private var searchText = ""
    @State private var catalog = false
    @State private var detail: SignalRow?
    private var typedReadings: [String: JSONValue] { store.data.statusByVehicle[v.id] ?? [:] }
    private var vep: [String: JSONValue] { store.data.vepByVehicle?[v.id] ?? [:] }
    var body: some View {
        let fields = SignalRow.create(typedReadings: typedReadings, vep: vep, selection: catalog ? .catalog : .presentKeys)
        let cards = VehicleCards(vehicle: v, fields: fields, consumption: store.data.consumptionByVehicle[v.id])
        let visibleItems = (catalog ? fields : cards.rows).filter {
            searchText.isEmpty || [$0.key, $0.title, $0.kind ?? "", tr($0.branch), CardItem.find($0).map { tr($0.group.rawValue) } ?? ""].contains { $0.localizedStandardContains(searchText) }
        }
        TelemetryPanel(vehicle: v, cards: cards, visibleItems: visibleItems, searchText: $searchText,
                       catalog: $catalog, open: { detail = $0 })
        .onChange(of: detail.map { row in !catalog && !cards.rows.contains { $0.id == row.id } }) { _, hidden in
            if hidden == true { detail = nil }
        }
        .sheet(item: $detail) { row in
            let current = row.branch == "VEP" ? vep[row.key] : typedReadings[row.key]
            SignalDetail(row: .init(key: row.key, kind: row.kind, branch: row.branch, value: current))
        }
    }
}

struct InspectableReading<Contents: View>: View {
    @Environment(\.debug) private var debug
    let open: () -> Void
    @ViewBuilder let content: Contents

    var body: some View {
        if debug {
            Button(action: open) { content }.buttonStyle(.plain)
        } else {
            content.accessibilityElement(children: .combine)
        }
    }
}

struct SignalDetail: View {
    let row: SignalRow
    @Environment(\.dismiss) var dismiss
    @Environment(\.debug) private var debug
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(row.title).font(.title2.bold()).textSelection(.enabled)
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let branch = row.branchSuffix {
                Text(branch).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let value = row.value {
                        if let level = row.displayState?.levelColor {
                            ColorLevelIndicator(level: level).font(.title2)
                                .frame(maxWidth: 250).textSelection(.enabled)
                        } else if row.bodyPart != nil, let status = row.displayState {
                            HStack(spacing: 10) {
                                status.icon.image.resizable().scaledToFit().frame(width: 32, height: 32)
                                    .accessibilityHidden(true)
                                Text(status.text).font(.title2).textSelection(.enabled)
                            }
                        } else {
                            Text(row.summary).font(.title2.monospacedDigit()).textSelection(.enabled)
                        }
                        if let measurementDate = row.reading?.observedAt { Text(formattedDate(measurementDate)).foregroundStyle(.secondary) }
                        SignalContentView(row: row)
                        DisclosureGroup("Datos originales") {
                            Text(verbatim: value.json).font(.system(.body, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    } else {
                        Text("Sin lectura para este vehículo.").foregroundStyle(.secondary).centerEmptyState()
                        if let kind = row.kind, let fields = Schema.types[kind]?.fields {
                            DisclosureGroup("Definición técnica") {
                                ForEach(fields.keys.sorted(), id: \.self) { tag in
                                    if let c = fields[tag] {
                                        Text("\(tag)   \(c.key)  ·  \(c.type)").font(.system(.body, design: .monospaced))
                                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(24).frame(minWidth: 560, idealWidth: 650, minHeight: 370, idealHeight: 490).background(.background)
        .onChange(of: debug) { if !debug { dismiss() } }
    }
}
#endif
