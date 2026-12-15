#if os(Linux)
import CAdwaita
import Foundation

/// The Telemetry page, like SignalExplorer and TelemetryPanel on macOS: the source, states
/// and alerts, compared measurements, the local history and every signal.
@MainActor
final class TelemetryPage {
    let widget: Widget
    weak var main: MainWindow? { didSet { store = main?.store } }
    /// The garage it shows. MainWindow sets it with `main`; tests set it alone.
    weak var store: GarageStore?
    private let sections = UI.vbox(spacing: 16)
    private let grid = UI.vbox(spacing: 10)
    private let count: Widget
    private let search: Widget
    /// Received signals or the full catalogue.
    let selection: Widget
    private var allStatuses = false
    private var comparison: String?
    private(set) var history: Widget?
    /// The vehicle and the signals the history panel offers. A new signal or the full
    /// catalogue rebuilds the panel, which keeps the chosen period.
    private(set) var historyContent: (vehicle: String, signals: Set<String>?)?

    init() {
        count = UI.label("", ["merche-mint", "monospace", "caption"], wrap: false)
        search = gtk_search_entry_new()!
        gtk_search_entry_set_placeholder_text(cast(search), tr("Buscar señales"))
        gtk_widget_set_hexpand(search, 1)
        let choices: [String] = [tr("Recibidas"), tr("Catálogo completo")]
        var names = choices.map { UnsafePointer(strdup($0)) } + [nil]
        selection = gtk_drop_down_new_from_strings(&names)!
        names.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
        gtk_widget_set_size_request(selection, 165, -1)

        // The signals panel keeps its search field and picker between updates.
        let inventory = UI.vbox(spacing: 0, ["merche-panel", "merche-panel-flush"])
        let header = UI.hbox(spacing: 8)
        gtk_widget_set_margin_start(header, 15)
        gtk_widget_set_margin_end(header, 15)
        gtk_widget_set_margin_top(header, 14)
        let title = UI.label(tr("Señales"), ["heading"], wrap: false)
        let spacer = UI.hbox()
        gtk_widget_set_hexpand(spacer, 1)
        UI.append(header, title, count, spacer, selection)
        let searchRow = UI.hbox()
        UI.margins(searchRow, 12)
        UI.append(searchRow, search)
        gtk_widget_set_margin_start(grid, 12)
        gtk_widget_set_margin_end(grid, 12)
        gtk_widget_set_margin_bottom(grid, 12)
        UI.append(inventory, header, searchRow, grid)

        let content = UI.vbox(spacing: 16)
        UI.append(content, sections, inventory)
        widget = UI.page(content, maxWidth: 1100, margin: 20)
        UI.style(widget, ["merche-telemetry"])

        on(search, "search-changed") { [weak self] in self?.rerender() }
        on(selection, "notify::selected") { [weak self] _ in self?.rerender() }
    }

    private var catalog: Bool { gtk_drop_down_get_selected(cast(selection)) == 1 }
    private var query: String { String(cString: gtk_editable_get_text(cast(search))).trimmingCharacters(in: .whitespaces) }

    func vehicleChanged() {
        allStatuses = false
        comparison = nil
        dropHistory()
    }

    private func dropHistory() {
        if let history { g_object_unref(UnsafeMutableRawPointer(history)) }
        history = nil
        historyContent = nil
    }

    private func rerender() {
        guard let vehicle = store?.vehicle else { return }
        render(vehicle)
    }

    func render(_ v: Vehicle) {
        guard let store else { return }
        let typed = store.data.statusByVehicle[v.id] ?? [:], vep = store.data.vepByVehicle?[v.id] ?? [:]
        let fields = SignalRow.create(typedReadings: typed, vep: vep, selection: catalog ? .catalog : .presentKeys)
        let cards = VehicleCards(vehicle: v, fields: fields, consumption: store.data.consumptionByVehicle[v.id])
        let text = query
        let visible = (catalog ? fields : cards.rows).filter { row in
            text.isEmpty || [row.key, row.title, row.kind ?? "", tr(row.branch), CardItem.find(row).map { tr($0.group.rawValue) } ?? ""]
                .contains { $0.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        let open: @MainActor (SignalRow) -> Void = { [weak self] row in
            if let main = self?.main { SignalDetailDialog.present(main: main, row: row) }
        }
        let points: (SignalRow) -> [GarageStore.Point] = { row in
            store.series(vehicle: v.id, branch: row.branch == "VEP" ? .vep : .typed, key: row.key)
        }

        // The history panel keeps its choices in HistoryPanel, so rebuild it only when
        // the vehicle or the signals it offers change.
        let signals = HistoryPanel.filter(cards.rows, catalog: catalog)
        if history == nil || historyContent?.vehicle != v.id || historyContent?.signals != signals {
            dropHistory()
            history = HistoryPanel.widget(store: store, vehicle: v, receivedSignals: signals).map { panel in
                g_object_ref_sink(UnsafeMutableRawPointer(panel))
                return panel
            }
            historyContent = (v.id, signals)
        }
        UI.clear(sections)
        UI.append(sections, sourceLine(store, vehicle: v))
        if let panel = statusPanel(cards.rows, open: open) { UI.append(sections, panel) }
        if let panel = comparedMeasurements(SignalComparison.create(cards.rows), open: open) { UI.append(sections, panel) }
        if let history, store.source == .service, catalog || !cards.rows.isEmpty { UI.append(sections, history) }

        gtk_label_set_text(cast(count), String(visible.count))
        UI.clear(grid)
        if visible.isEmpty {
            let empty = UI.label(text.isEmpty ? tr("Sin lecturas disponibles") : tr("Sin coincidencias"), ["dim-label"], wrap: false)
            gtk_widget_set_halign(empty, GTK_ALIGN_CENTER)
            gtk_widget_set_size_request(empty, -1, 125)
            UI.append(grid, empty)
        } else if catalog {
            UI.append(grid, Self.signalGrid(visible, points: points, open: open))
        } else {
            receivedSignals(visible, searching: !text.isEmpty, points: points, open: open)
        }
    }

    private func sourceLine(_ store: GarageStore, vehicle: Vehicle) -> Widget {
        let line = UI.hbox(spacing: 12)
        let source: String
        switch store.source {
        case .file(let name): source = name
        case .service: source = store.account(for: vehicle.id).map { "Mercedes me · " + $0.name } ?? "Mercedes me"
        case .empty: source = tr("Sin fuente")
        }
        let label = UI.iconLabel(store.source == .service ? "network-wireless-symbolic" : "text-x-generic-symbolic", source, ["heading"])
        gtk_widget_set_hexpand(label, 1)
        UI.append(line, label)
        if let status = store.telemetryStatus {
            let text = UI.label(status, ["caption", "dim-label"])
            gtk_label_set_xalign(cast(text), 1)
            gtk_label_set_max_width_chars(cast(text), 40)
            UI.append(line, text)
        }
        return line
    }

    /// States and alerts, like statusPanel in TelemetryPanel.swift.
    private func statusPanel(_ received: [SignalRow], open: @escaping @MainActor (SignalRow) -> Void) -> Widget? {
        let states = received.filter { $0.normalizedKey != "fullupdate" && CardItem.find($0) == nil && $0.displayState != nil }
        guard !states.isEmpty else { return nil }
        let panel = UI.vbox(spacing: 12, ["merche-panel"])
        UI.margins(panel, 0)
        let header = UI.hbox(spacing: 8)
        let title = UI.iconLabel("preferences-system-symbolic", tr("Estados y avisos"), ["heading"])
        gtk_widget_set_hexpand(title, 1)
        UI.append(header, title)
        if states.count > 6 {
            let toggle = UI.button(allStatuses ? tr("Ver menos") : tr("Ver los %@", states.count), ["flat"]) { [weak self] in
                self?.allStatuses.toggle()
                self?.rerender()
            }
            UI.append(header, toggle)
        }
        let tiles = gtk_flow_box_new()!
        gtk_flow_box_set_selection_mode(cast(tiles), GTK_SELECTION_NONE)
        gtk_flow_box_set_homogeneous(cast(tiles), 1)
        gtk_flow_box_set_column_spacing(cast(tiles), 10)
        gtk_flow_box_set_row_spacing(cast(tiles), 10)
        gtk_flow_box_set_min_children_per_line(cast(tiles), guint(min(states.count, 3)))
        gtk_flow_box_set_max_children_per_line(cast(tiles), guint(states.count < 4 ? states.count : 6))
        for row in allStatuses ? states : Array(states.prefix(6)) {
            guard let status = row.displayState else { continue }
            let tile = UI.hbox(spacing: 10, ["merche-status-tile"])
            gtk_widget_set_size_request(tile, 165, 55)
            let text = UI.vbox(spacing: 3)
            gtk_widget_set_hexpand(text, 1)
            gtk_widget_set_valign(text, GTK_ALIGN_CENTER)
            UI.append(text, UI.label(row.title, ["caption", "dim-label"]))
            if let level = status.levelColor {
                UI.append(text, TelemetryWidgets.level(level))
            } else {
                UI.append(text, UI.label(status.text, ["heading"]))
            }
            UI.append(tile, TelemetryWidgets.statusIcon(status, size: 32), text)
            gtk_widget_set_tooltip_text(tile, row.titleWithBranch)
            gtk_flow_box_append(cast(tiles), Self.inspectable(tile, row, open: open))
        }
        UI.append(panel, header, tiles)
        return panel
    }

    /// Readings of one family in the same unit, like ComparedMeasurements.
    private func comparedMeasurements(_ groups: [SignalComparison], open: @escaping @MainActor (SignalRow) -> Void) -> Widget? {
        guard let group = groups.first(where: { $0.id == comparison }) ?? groups.first else { return nil }
        let panel = UI.vbox(spacing: 0, ["merche-panel"])
        let header = UI.hbox(spacing: 8)
        gtk_widget_set_margin_bottom(header, 8)
        let title = UI.iconLabel("view-grid-symbolic", groups.count == 1 ? group.title : tr("Comparar medidas"), ["heading"])
        gtk_widget_set_hexpand(title, 1)
        UI.append(header, title)
        if groups.count > 1 {
            var names = groups.map { UnsafePointer(strdup($0.title + " · " + $0.unitSymbol)) } + [nil]
            let picker = gtk_drop_down_new_from_strings(&names)!
            names.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
            gtk_drop_down_set_selected(cast(picker), guint(groups.firstIndex { $0.id == group.id } ?? 0))
            let ids = groups.map(\.id)
            on(picker, "notify::selected") { [weak self] _ in
                let index = Int(gtk_drop_down_get_selected(cast(picker)))
                guard let self, ids.indices.contains(index), ids[index] != self.comparison else { return }
                self.comparison = ids[index]
                self.rerender()
            }
            UI.append(header, picker)
        }
        UI.append(panel, header)
        let byTitle = Dictionary(grouping: group.rows, by: \.title)
        for row in group.rows {
            guard let value = row.reading?.magnitude else { continue }
            if row.id != group.rows.first?.id { UI.append(panel, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)) }
            let line = UI.hbox(spacing: 6)
            gtk_widget_set_margin_top(line, 7)
            gtk_widget_set_margin_bottom(line, 7)
            let name = UI.label((byTitle[row.title]?.count ?? 0) > 1 ? row.titleWithBranch : row.title, [])
            gtk_widget_set_hexpand(name, 1)
            UI.append(line, name, UI.label(formattedNumber(value), ["merche-compare-value", "numeric"], wrap: false),
                      UI.label(group.unitSymbol, ["dim-label"], wrap: false))
            UI.append(panel, Self.inspectable(line, row, open: open))
        }
        return panel
    }

    /// Received signals, like ReceivedSignals: group cards, individual readings, and the
    /// readings that the Summary page already shows, folded under "Vehicle status".
    private func receivedSignals(_ rows: [SignalRow], searching: Bool, points: @escaping (SignalRow) -> [GarageStore.Point],
                                 open: @escaping @MainActor (SignalRow) -> Void) {
        let groups = Dictionary(grouping: rows) { CardItem.find($0)?.group.withSchema == true }
        let inOverview = groups[true] ?? []
        let inventory = VehicleInventory(groups[false] ?? [])
        let individual = searching ? inventory.individualValues + inOverview : inventory.individualValues
        if !inventory.cards.isEmpty {
            let flow = gtk_flow_box_new()!
            gtk_flow_box_set_selection_mode(cast(flow), GTK_SELECTION_NONE)
            gtk_flow_box_set_homogeneous(cast(flow), 1)
            gtk_flow_box_set_column_spacing(cast(flow), 12)
            gtk_flow_box_set_row_spacing(cast(flow), 12)
            gtk_flow_box_set_max_children_per_line(cast(flow), 3)
            for card in inventory.cards {
                let widget = VehicleStatusCard.group(card, open: open)
                gtk_widget_set_size_request(widget, 352, -1)
                gtk_flow_box_append(cast(flow), widget)
            }
            UI.append(grid, flow)
        }
        if !individual.isEmpty { UI.append(grid, Self.signalGrid(individual, points: points, open: open)) }
        if !searching, !inOverview.isEmpty {
            let expander = gtk_expander_new(nil)!
            let label = UI.hbox(spacing: 8)
            UI.append(label, UI.label(tr("Estado del vehículo"), [], wrap: false), UI.label(String(inOverview.count), ["dim-label", "numeric"], wrap: false))
            gtk_expander_set_label_widget(cast(expander), label)
            let inner = Self.signalGrid(inOverview, points: points, open: open)
            gtk_widget_set_margin_top(inner, 6)
            gtk_expander_set_child(cast(expander), inner)
            gtk_widget_set_margin_top(expander, 4)
            UI.append(grid, expander)
        }
    }

    /// Signal cards, like SignalGrid on macOS.
    static func signalGrid(_ rows: [SignalRow], points: (SignalRow) -> [GarageStore.Point],
                           open: @escaping @MainActor (SignalRow) -> Void) -> Widget {
        let byTitle = Dictionary(grouping: rows, by: \.title)
        let flow = gtk_flow_box_new()!
        gtk_flow_box_set_selection_mode(cast(flow), GTK_SELECTION_NONE)
        gtk_flow_box_set_homogeneous(cast(flow), 1)
        gtk_flow_box_set_column_spacing(cast(flow), 8)
        gtk_flow_box_set_row_spacing(cast(flow), 8)
        gtk_flow_box_set_max_children_per_line(cast(flow), 8)
        for row in rows {
            let title = (byTitle[row.title]?.count ?? 0) > 1 ? row.titleWithBranch : row.title
            let card = UI.vbox(spacing: 6, ["merche-signal-card"])
            gtk_widget_set_size_request(card, 165, 65)
            UI.append(card, UI.label(title, ["dim-label", "merche-subheadline"]))
            let status = row.displayState
            let zones = row.zoneTemperatures
            if !zones.isEmpty {
                for zone in zones {
                    let item = UI.vbox(spacing: 3)
                    let line = UI.hbox(spacing: 6)
                    UI.append(line, UI.label(zone.temperature, ["heading", "numeric"], wrap: false))
                    if let activity = zone.activity { UI.append(line, UI.label(activity, ["caption", "dim-label"], wrap: false)) }
                    UI.append(item, UI.label(zone.name, ["caption", "dim-label"]), line)
                    UI.append(card, item)
                }
            } else if let level = status?.levelColor {
                UI.append(card, TelemetryWidgets.level(level))
            } else {
                let line = UI.hbox(spacing: 6)
                let value = UI.label(row.summary, ["heading", "numeric"] + (row.value == nil ? ["dim-label"] : []))
                gtk_widget_set_hexpand(value, 1)
                UI.append(line, value)
                if let level = row.percentage {
                    UI.append(line, TelemetryWidgets.ring(level))
                } else if let status {
                    UI.append(line, TelemetryWidgets.statusIcon(status, size: 23))
                } else if let trace = TelemetryWidgets.trace(points(row)) {
                    UI.append(line, trace)
                } else if row.received, let icon = row.pictogram {
                    UI.append(line, Assets.icon(icon, size: 22, ["dim-label"]))
                }
                UI.append(card, line)
            }
            gtk_flow_box_append(cast(flow), inspectable(card, row, open: open))
        }
        return flow
    }

    /// In debug mode a reading opens its details, like InspectableReading on macOS.
    private static func inspectable(_ content: Widget, _ row: SignalRow, open: @escaping @MainActor (SignalRow) -> Void) -> Widget {
        guard MainWindow.debug else { return content }
        let button = gtk_button_new()!
        gtk_button_set_child(cast(button), content)
        UI.style(button, ["flat", "merche-reading-button"])
        on(button, "clicked") { open(row) }
        return button
    }
}
#endif
