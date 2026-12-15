#if os(Linux)
import CAdwaita
import Foundation

/// The Summary page, like Overview in Merche/Panel.swift.
@MainActor
final class OverviewPage {
    let widget: Widget
    weak var main: MainWindow?
    private let content = UI.vbox(spacing: 16)
    private let header = VehicleHeaderView()
    private var statusGroup: VehicleGroup?

    init() {
        let page = UI.vbox(spacing: 0)
        let padded = UI.vbox(spacing: 0)
        UI.margins(content, 22)
        UI.append(padded, content)
        UI.append(page, header.widget, padded)
        // On tall windows, keep the content at its natural height instead of stretching the cards.
        gtk_widget_set_valign(page, GTK_ALIGN_START)
        let scroll = gtk_scrolled_window_new()!
        // Reserve the scrollbar so the photo's height, which follows the width, stays put.
        gtk_scrolled_window_set_policy(cast(scroll), GTK_POLICY_NEVER, GTK_POLICY_ALWAYS)
        gtk_scrolled_window_set_child(cast(scroll), page)
        // Lay the page out at its natural height, so the photo keeps its height for the width.
        if let viewport = gtk_scrolled_window_get_child(cast(scroll)) {
            gtk_scrollable_set_vscroll_policy(cast(viewport), GTK_SCROLL_NATURAL)
            gtk_viewport_set_scroll_to_focus(cast(viewport), 0)
        }
        gtk_widget_set_vexpand(scroll, 1)
        UI.style(scroll, ["merche-overview"])
        widget = scroll
    }

    func vehicleChanged() {
        statusGroup = nil
        if let main, let vehicle = main.store.vehicle { header.load(vehicle, main: main) }
    }

    func render(_ v: Vehicle) {
        guard let main else { return }
        let store = main.store
        header.refresh()
        UI.clear(content)
        let rows = SignalRow.create(typedReadings: store.data.statusByVehicle[v.id] ?? [:],
                                    vep: store.data.vepByVehicle?[v.id] ?? [:], selection: .presentKeys)
        let cards = VehicleCards(vehicle: v, fields: rows, consumption: store.data.consumptionByVehicle[v.id])
        let measurements = cards.overviewMeasurements

        if let status = store.telemetryStatus {
            UI.append(content, UI.iconLabel("emblem-synchronizing-symbolic", status, ["caption", "dim-label"]))
        }
        if store.selectedAccount?.isConnected == true, let bar = ControlsPage.compactBar(main: main, vehicle: v) {
            UI.append(content, bar)
        }
        if !measurements.isEmpty {
            let row = UI.hbox(spacing: 12)
            gtk_box_set_homogeneous(cast(row), 1)
            for measurement in measurements {
                UI.append(row, Self.measurementCard(measurement.signal, measurement.row, charge: VehicleCharge(battery: measurement.row, rows: cards.rows)))
            }
            UI.append(content, row)
        }
        if let consumption = cards.consumption {
            UI.append(content, Self.consumptionCard(consumption))
            if let timestamp = store.cachedConsumption {
                UI.append(content, UI.iconLabel("alarm-symbolic", tr("Consumo guardado el ") + formattedDate(timestamp), ["caption", "dim-label"]))
            }
        } else if store.loadingConsumption.contains(v.id) {
            let line = UI.hbox(spacing: 8)
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(cast(spinner))
            UI.append(line, spinner, UI.label(tr("Consultando consumo…"), ["dim-label"], wrap: false))
            UI.append(content, line)
        }
        if let error = store.consumptionErrors[v.id], !store.loadingConsumption.contains(v.id) {
            let row = UI.hbox(spacing: 12)
            let expander = gtk_expander_new(tr("No se pudo actualizar el consumo"))!
            gtk_expander_set_child(cast(expander), UI.label(error, ["dim-label"], selectable: true))
            gtk_widget_set_hexpand(expander, 1)
            UI.style(expander, ["dim-label"])
            UI.append(row, expander, UI.button(tr("Reintentar")) { Task { await store.loadConsumption(v.id) } })
            UI.append(content, row)
        }
        if let location = store.data.location(for: v.id) {
            if let map = VehicleMapView.widget(vehicle: v, location: location, silhouette: store.images[v.id]?[.topView]?.mapSilhouette) {
                UI.append(content, map)
            } else {
                UI.append(content, Self.locationCard(location))
            }
        }
        let groups = VehicleInventory(cards.rows).cards.filter { $0.group.withSchema }
        if let card = VehicleStatusCard.summary(cards: groups, selection: statusGroup, photo: store.images[v.id]?[.topView],
                                                select: { [weak self] group in
                                                    self?.statusGroup = group
                                                    self?.main?.scheduleRender()
                                                }, open: { [weak main] row in
                                                    if let main { SignalDetailDialog.present(main: main, row: row) }
                                                }) {
            let section = UI.vbox(spacing: 10)
            let heading = UI.hbox()
            let title = UI.label(tr("Estado del vehículo"), ["heading"], wrap: false)
            gtk_widget_set_hexpand(title, 1)
            UI.append(heading, title, UI.button(tr("Ver telemetría")) { [weak main] in main?.select(section: "telemetria") })
            UI.append(section, heading, card)
            UI.append(content, section)
        }
    }

    /// A measurement card, like MeasurementCard on macOS: name and value on the left,
    /// the battery gauge or the signal's pictogram on the right, and the reading time below.
    private static func measurementCard(_ signal: Signal, _ row: SignalRow, charge: VehicleCharge?) -> Widget {
        let card = UI.card(spacing: 5)
        let top = UI.hbox(spacing: 4)
        let text = UI.vbox(spacing: 6)
        gtk_widget_set_hexpand(text, 1)
        UI.append(text, UI.label(signal.name, ["dim-label"]), UI.label(row.summary, ["merche-measure-value", "numeric"]))
        UI.append(top, text)
        if let charge {
            UI.append(top, BatteryGauge.widget(charge))
        } else {
            let icon = Assets.icon(signal.pictogram, size: 26, ["dim-label"])
            gtk_widget_set_valign(icon, GTK_ALIGN_START)
            UI.append(top, icon)
        }
        gtk_widget_set_size_request(top, -1, 54)
        UI.append(card, top)
        if let charge, !charge.detail.isEmpty {
            UI.append(card, UI.label(charge.detail, charge.status == .error ? ["caption", "error"] : ["caption", "dim-label"]))
        }
        let spacer = UI.vbox()
        gtk_widget_set_vexpand(spacer, 1)
        UI.append(card, spacer)
        if let date = row.reading?.observedAt { UI.append(card, UI.label(formattedDate(date), ["caption", "dim-label"])) }
        return card
    }

    /// The consumption card, like ConsumptionCard on macOS.
    static func consumptionCard(_ consumption: Consumption) -> Widget {
        let card = UI.card(spacing: 14)
        func period(_ kind: String?) -> String {
            switch kind { case "SINCE_RESET": tr("Media desde el último reinicio"); case "LIFETIME": tr("Media histórica"); default: kind ?? tr("Media individual") }
        }
        let branches = [(tr("Consumo eléctrico"), ImageResource.electricConsumption, consumption.electric),
                        (tr("Consumo de combustible"), ImageResource.overallConsumption, consumption.liquid)]
            .compactMap { name, icon, branch in branch.map { (name, icon, $0) } }
        for (index, (name, icon, branch)) in branches.enumerated() {
            if index > 0 { UI.append(card, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)) }
            let row = UI.hbox(spacing: 22)
            let own = UI.vbox(spacing: 5)
            let title = UI.hbox(spacing: 8)
            UI.append(title, Assets.icon(icon, size: 22), UI.label(name, ["heading"], wrap: false))
            UI.append(own, title)
            if let average = branch.individual?.avg {
                let value = UI.hbox(spacing: 6)
                UI.append(value, UI.label(formattedNumber(average), ["merche-consumption-value", "numeric"], wrap: false),
                          UI.label(branch.unitSymbol, ["merche-consumption-unit", "dim-label"], wrap: false))
                gtk_widget_set_valign(value, GTK_ALIGN_BASELINE_FILL)
                UI.append(own, value, UI.label(period(branch.individual?.consumptionType), ["caption", "dim-label"]))
            }
            UI.append(row, own)
            if let group = branch.group {
                UI.append(row, gtk_separator_new(GTK_ORIENTATION_VERTICAL))
                let reference = UI.vbox(spacing: 10)
                gtk_widget_set_hexpand(reference, 1)
                UI.append(reference, UI.label(tr("Grupo de referencia"), ["heading"]))
                let columns = UI.hbox(spacing: 12)
                gtk_box_set_homogeneous(cast(columns), 1)
                for (label, value) in [(tr("Mínimo"), group.min), (tr("Media"), group.avg), (tr("Máximo"), group.max)] {
                    guard let value else { continue }
                    let column = UI.vbox(spacing: 4)
                    UI.append(column, UI.label(label, ["caption", "dim-label"]),
                              UI.label(formattedNumber(value) + " " + branch.unitSymbol, ["heading", "numeric"], wrap: false))
                    UI.append(columns, column)
                }
                UI.append(reference, columns)
                UI.append(row, reference)
            }
            UI.append(card, row)
        }
        return card
    }

    /// The last position as text with a link to the map, when no map widget is available.
    private static func locationCard(_ location: VehicleLocation) -> Widget {
        let card = UI.card(spacing: 4)
        let row = UI.hbox(spacing: 12)
        let text = UI.vbox(spacing: 4)
        gtk_widget_set_hexpand(text, 1)
        // GTK sets the C locale from the environment, so format coordinates with a fixed decimal point.
        let posix = Locale(identifier: "en_US_POSIX")
        UI.append(text, UI.label(tr("Ubicación"), ["heading"]),
                  UI.label(String(format: "%.5f, %.5f", locale: posix, location.latitude, location.longitude), ["numeric"], selectable: true))
        if let date = location.observedAt { UI.append(text, UI.label(formattedDate(date), ["caption", "dim-label"])) }
        let open = UI.button(tr("Abrir en el mapa")) {
            let url = "https://www.openstreetmap.org/?mlat=\(location.latitude)&mlon=\(location.longitude)#map=17/\(location.latitude)/\(location.longitude)"
            let launcher = gtk_uri_launcher_new(url)!
            gtk_uri_launcher_launch(launcher, nil, nil, nil, nil)
            g_object_unref(launcher)
        }
        gtk_widget_set_valign(open, GTK_ALIGN_CENTER)
        UI.append(row, Assets.icon(ImageResource.carLocation, size: 26, ["dim-label"]), text, open)
        UI.append(card, row)
        return card
    }
}
#endif
