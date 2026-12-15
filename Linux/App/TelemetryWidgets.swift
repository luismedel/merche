#if os(Linux)
import CAdwaita
import Foundation

/// Small pieces shared by the Summary and Telemetry pages, ported from
/// Merche/TelemetryPanel.swift, Merche/LevelColor.swift and Merche/SignalExplorer.swift.
@MainActor
enum TelemetryWidgets {
    /// The palette of the macOS telemetry panel.
    enum Tone { case mint, sky, amber, red }

    static func rgb(_ tone: Tone) -> (Double, Double, Double) {
        let dark = Assets.isDark
        switch tone {
        case .mint: return dark ? (0.40, 0.90, 0.75) : (0, 0.46, 0.34)
        case .sky: return dark ? (0.48, 0.78, 0.99) : (0, 0.48, 1)
        case .amber: return dark ? (1, 0.75, 0.43) : (0.75, 0.39, 0.02)
        case .red: return (1, 0.23, 0.19)
        }
    }

    static func tone(of status: DisplayState) -> (Double, Double, Double) {
        if let level = status.levelColor { return (level.color.red, level.color.green, level.color.blue) }
        switch status.tone {
        case .neutral: return rgb(.sky)
        case .active: return rgb(.mint)
        case .warning: return rgb(.amber)
        case .alert: return rgb(.red)
        }
    }

    static func css(_ color: (Double, Double, Double), alpha: Double = 1) -> String {
        "rgba(\(Int(color.0 * 255)), \(Int(color.1 * 255)), \(Int(color.2 * 255)), \(alpha))"
    }

    /// A widget tinted with an inline colour through a one-off CSS class.
    static func tint(_ widget: Widget, color: (Double, Double, Double), background: Double? = nil) {
        let name = "merche-tint-" + [color.0, color.1, color.2, background ?? 0].map { String(Int($0 * 1000)) }.joined(separator: "-")
        if tints.insert(name).inserted {
            let fill = background.map { "background-color: \(css(color, alpha: $0)); border-radius: 6px;" } ?? ""
            UI.loadStyles(".\(name) { color: \(css(color)); \(fill) }")
        }
        UI.style(widget, [name])
    }
    private static var tints: Set<String> = []

    /// The icon tile of a status, like StatusIcon on macOS.
    static func statusIcon(_ status: DisplayState, size: Int32) -> Widget {
        let tile = UI.vbox()
        gtk_widget_set_size_request(tile, size, size)
        gtk_widget_set_valign(tile, GTK_ALIGN_CENTER)
        tint(tile, color: tone(of: status), background: 0.12)
        if let icon = VehicleStatusCard.statusIcon(status.icon, size: size - 10) {
            gtk_widget_set_vexpand(icon, 1)
            gtk_widget_set_valign(icon, GTK_ALIGN_CENTER)
            UI.append(tile, icon)
        }
        return tile
    }

    /// A level such as "Green · 3 of 3" with segment bars, like ColorLevelIndicator.
    static func level(_ level: LevelColor, large: Bool = false) -> Widget {
        let box = UI.vbox(spacing: 5)
        let top = UI.hbox(spacing: 6)
        let name = UI.label(level.name, [large ? "title-2" : "heading"])
        gtk_widget_set_hexpand(name, 1)
        UI.append(top, name, UI.label(tr("%@ de %@", level.position, level.total), ["caption", "dim-label", "numeric"], wrap: false))
        let segments = UI.hbox(spacing: 3)
        gtk_box_set_homogeneous(cast(segments), 1)
        let color = (level.color.red, level.color.green, level.color.blue)
        for segment in 1...max(1, level.total) {
            let bar = UI.vbox()
            gtk_widget_set_size_request(bar, -1, 5)
            UI.style(bar, ["merche-segment"])
            if segment <= level.position { tint(bar, color: color, background: 1) }
            UI.append(segments, bar)
        }
        UI.append(box, top, segments)
        gtk_widget_set_tooltip_text(box, level.text)
        return box
    }

    /// A circular level gauge, like LevelRing.
    static func ring(_ level: Double) -> Widget {
        let color = rgb(.mint)
        return UI.drawing(width: 21, height: 21) { cairo, w, h in
            let radius = min(w, h) / 2 - 3.5
            cairo_set_line_width(cairo, 3)
            cairo_set_source_rgba(cairo, color.0, color.1, color.2, 0.16)
            cairo_arc(cairo, w / 2, h / 2, radius, 0, 2 * .pi)
            cairo_stroke(cairo)
            cairo_set_line_cap(cairo, CAIRO_LINE_CAP_ROUND)
            cairo_set_source_rgba(cairo, color.0, color.1, color.2, 1)
            cairo_arc(cairo, w / 2, h / 2, radius, -.pi / 2, -.pi / 2 + 2 * .pi * min(max(level, 0), 100) / 100)
            cairo_stroke(cairo)
        }
    }

    /// A small line chart of recent samples, like Trace.
    static func trace(_ points: [GarageStore.Point]) -> Widget? {
        guard points.count > 1, let first = points.first, let last = points.last,
              let minimum = points.map(\.value).min(), let maximum = points.map(\.value).max() else { return nil }
        let duration = last.timestamp.timeIntervalSince(first.timestamp)
        guard duration > 0 else { return nil }
        let color = rgb(.sky)
        return UI.drawing(width: 36, height: 16) { cairo, w, h in
            for (index, point) in points.enumerated() {
                let x = point.timestamp.timeIntervalSince(first.timestamp) / duration * w
                let y = 1 + (maximum == minimum ? 0.5 : (maximum - point.value) / (maximum - minimum)) * (h - 2)
                if index == 0 { cairo_move_to(cairo, x, y) } else { cairo_line_to(cairo, x, y) }
            }
            cairo_set_source_rgba(cairo, color.0, color.1, color.2, 1)
            cairo_set_line_width(cairo, 1.5)
            cairo_stroke(cairo)
        }
    }
}

/// The details of one signal, like SignalDetail on macOS, shown from debug mode.
@MainActor
enum SignalDetailDialog {
    static func present(main: MainWindow, row: SignalRow) {
        guard let vehicle = main.store.vehicle else { return }
        let data = main.store.data
        let value = row.branch == "VEP" ? data.vepByVehicle?[vehicle.id]?[row.key] : data.statusByVehicle[vehicle.id]?[row.key]
        let current = SignalRow(key: row.key, kind: row.kind, branch: row.branch, value: value)

        let dialog = adw_dialog_new()!
        adw_dialog_set_title(cast(dialog), current.title)
        adw_dialog_set_content_width(cast(dialog), 650)
        adw_dialog_set_content_height(cast(dialog), 490)
        let content = UI.vbox(spacing: 10)
        if let branch = current.branchSuffix { UI.append(content, UI.label(branch, ["dim-label"], selectable: true)) }
        if let value {
            if let level = current.displayState?.levelColor {
                let indicator = TelemetryWidgets.level(level, large: true)
                gtk_widget_set_size_request(indicator, 250, -1)
                gtk_widget_set_halign(indicator, GTK_ALIGN_START)
                UI.append(content, indicator)
            } else if current.bodyPart != nil, let status = current.displayState {
                let line = UI.hbox(spacing: 10)
                if let icon = VehicleStatusCard.statusIcon(status.icon, size: 32) { UI.append(line, icon) }
                UI.append(line, UI.label(status.text, ["title-2"], selectable: true))
                UI.append(content, line)
            } else {
                UI.append(content, UI.label(current.summary, ["title-2", "numeric"], selectable: true))
            }
            if let date = current.reading?.observedAt { UI.append(content, UI.label(formattedDate(date), ["dim-label"])) }
            if current.timeText == nil, let payload = current.payload, let reading = current.reading,
               reading.status == nil || reading.status == "VALUE_SET" {
                switch payload.value {
                case .array(let array) where !array.isEmpty:
                    let sample = Array(array.prefix(32))
                    if reading.durationUnit == nil, !EnumValues.isEnum(EnumValues.item(of: payload.kind)),
                       sample.allSatisfy({ $0.number?.isFinite == true }) {
                        UI.append(content, bars(sample.compactMap(\.number)))
                        if array.count > sample.count {
                            UI.append(content, UI.label(tr("Primeros %@ de %@ elementos", sample.count, array.count), ["caption", "dim-label"]))
                        }
                    } else {
                        fields(payload.value, kind: payload.kind, units: reading.durationUnit, into: content)
                    }
                    UI.append(content, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
                case .map(let map) where !map.isEmpty:
                    fields(payload.value, kind: payload.kind, units: nil, into: content)
                    UI.append(content, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
                default: break
                }
            }
            let raw = gtk_expander_new(tr("Datos originales"))!
            gtk_expander_set_child(cast(raw), UI.label(value.json, ["monospace"], selectable: true))
            UI.append(content, raw)
        } else {
            UI.append(content, UI.label(tr("Sin lectura para este vehículo."), ["dim-label"]))
            if let kind = current.kind, let definition = Schema.types[kind]?.fields {
                let technical = gtk_expander_new(tr("Definición técnica"))!
                let lines = definition.keys.sorted().compactMap { tag in definition[tag].map { "\(tag)   \($0.key)  ·  \($0.type)" } }
                gtk_expander_set_child(cast(technical), UI.label(lines.joined(separator: "\n"), ["monospace"], selectable: true))
                UI.append(content, technical)
            }
        }
        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), adw_header_bar_new())
        adw_toolbar_view_set_content(cast(toolbar), UI.page(content, maxWidth: 650, margin: 24))
        adw_dialog_set_child(cast(dialog), toolbar)
        adw_dialog_present(cast(dialog), main.window)
    }

    /// Content fields as rows, like ContentFields and ContentRow on macOS.
    private static func fields(_ value: JSONValue, kind: String?, units: DurationUnit?, into box: Widget) {
        func line(_ name: String, _ text: String) -> Widget {
            let row = UI.hbox(spacing: 12)
            let title = UI.label(name, ["dim-label"])
            gtk_widget_set_hexpand(title, 1)
            UI.append(row, title, UI.label(text, [], wrap: false, selectable: true))
            return row
        }
        func row(_ name: String, _ item: JSONValue, kind: String?, key: String?, itemUnit: DurationUnit?) -> Widget {
            let reading = Reading(item, key: key)
            if let time = TelemetryTime(key: key, kind: kind)?.text(item, kind: kind) ?? TelemetryTime.isoTime(item) {
                return line(name, time)
            }
            switch item {
            case .array(let values) where !values.isEmpty: return nested(name, item, kind: kind, reading: reading, units: reading.durationUnit ?? itemUnit)
            case .map(let map) where !map.isEmpty: return nested(name, item, kind: kind, reading: reading, units: reading.durationUnit ?? itemUnit)
            default:
                let duration = reading.durationText ?? item.number.flatMap { itemUnit?.text($0) }
                return line(name, EnumValues.label(item, kind: kind) ?? duration ?? item.summary)
            }
        }
        func nested(_ name: String, _ item: JSONValue, kind: String?, reading: Reading, units: DurationUnit?) -> Widget {
            let summary = reading.durationText ?? (reading.magnitude != nil || (reading.status != nil && reading.status != "VALUE_SET") ? reading.text : item.summary)
            let expander = gtk_expander_new(name + "  ·  " + summary)!
            let inner = UI.vbox(spacing: 6)
            gtk_widget_set_margin_start(inner, 8)
            fields(item, kind: kind, units: units, into: inner)
            gtk_expander_set_child(cast(expander), inner)
            return expander
        }
        switch value {
        case .map(let map):
            for key in map.keys.sorted().prefix(32) {
                if let field = map[key] {
                    UI.append(box, row(SignalNames.title(key, fallback: tr("Campo adicional")), field, kind: EnumValues.field(key, of: kind), key: key, itemUnit: nil))
                }
            }
            if map.count > 32 { UI.append(box, UI.label(tr("Primeros 32 de %@ campos", map.count), ["caption", "dim-label"])) }
        case .array(let array):
            for (index, item) in array.prefix(32).enumerated() {
                UI.append(box, row(tr("Elemento %@", index + 1), item, kind: EnumValues.item(of: kind), key: nil, itemUnit: units))
            }
            if array.count > 32 { UI.append(box, UI.label(tr("Primeros 32 de %@ elementos", array.count), ["caption", "dim-label"])) }
        default: break
        }
    }

    /// A bar chart of numeric array items, like the Chart in SignalContentView.
    private static func bars(_ values: [Double]) -> Widget {
        let color = TelemetryWidgets.rgb(.mint)
        let chart = UI.drawing(width: 400, height: 130) { cairo, w, h in
            guard let maximum = values.map(abs).max(), maximum > 0 else { return }
            let step = w / Double(values.count)
            cairo_set_source_rgba(cairo, color.0, color.1, color.2, 0.85)
            for (index, value) in values.enumerated() {
                let barHeight = abs(value) / maximum * (h - 4)
                cairo_rectangle(cairo, Double(index) * step + step * 0.15, h - barHeight, step * 0.7, barHeight)
            }
            cairo_fill(cairo)
        }
        gtk_widget_set_hexpand(chart, 1)
        return chart
    }
}
#endif
