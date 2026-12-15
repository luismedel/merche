#if os(Linux)
import CAdwaita
import Foundation

/// What the history panel shows for one vehicle. The Telemetry page rebuilds its
/// widgets often, so the choices and the last loaded data outlive each panel.
@MainActor
final class HistoryState {
    var signals: [HistorySignal] = []
    var signalID: Int64?
    var range = HistoryRange.hour
    var fromTime = Date.now.addingTimeInterval(-86400)
    var untilTime = Date.now
    var limit = 30
    var period: HistoryPeriod?
    var failure: String?
    var isLoading = true
    var expanded = false
    var receivedSignals: Set<String>?
}

/// The history panel, like HistoryView in Merche/HistoryView.swift: the period and
/// signal pickers, the chart, and the readings received. It reloads every 30 seconds
/// for rolling periods and whenever new readings are stored, while it's on screen.
@MainActor
final class HistoryController {
    let widget: Widget
    private let store: GarageStore
    let vehicle: String
    private let initialKey: String?
    private let state: HistoryState

    private var signals: [HistorySignal] { get { state.signals } set { state.signals = newValue } }
    private var signalID: Int64? { get { state.signalID } set { state.signalID = newValue } }
    private var range: HistoryRange { get { state.range } set { state.range = newValue } }
    private var fromTime: Date { get { state.fromTime } set { state.fromTime = newValue } }
    private var untilTime: Date { get { state.untilTime } set { state.untilTime = newValue } }
    private var limit: Int { get { state.limit } set { state.limit = newValue } }
    private var period: HistoryPeriod? { get { state.period } set { state.period = newValue } }
    private var failure: String? { get { state.failure } set { state.failure = newValue } }
    private var isLoading: Bool { get { state.isLoading } set { state.isLoading = newValue } }
    private var expanded: Bool { get { state.expanded } set { state.expanded = newValue } }
    private var receivedSignals: Set<String>? { state.receivedSignals }

    private let rangePicker: Widget
    private let dates: Widget
    private let fromButton: Widget
    private let untilButton: Widget
    private let signalRow: Widget
    private var signalPicker: Widget?
    private var listedSignals: [Int64] = []
    private let errorLabel: Widget
    private let body: Widget
    private var task: Task<Void, Never>?
    private var updatingPickers = false
    private var mapped = false

    /// Builds the panel from `state`. Changed received signals load the data again.
    init(store: GarageStore, vehicle: String, state: HistoryState, initialKey: String?,
         receivedSignals: Set<String>?, showTitle: Bool) {
        self.store = store
        self.vehicle = vehicle
        self.initialKey = initialKey
        self.state = state
        if state.receivedSignals != receivedSignals {
            state.receivedSignals = receivedSignals
            state.period = nil
            state.isLoading = true
        }
        widget = showTitle ? UI.card(spacing: 12) : UI.vbox(spacing: 12)

        let header = UI.hbox(spacing: 8)
        if showTitle {
            let title = UI.iconLabel("document-open-recent-symbolic", tr("Histórico"), ["heading"])
            gtk_widget_set_hexpand(title, 1)
            UI.append(header, title)
        } else {
            let spacer = UI.hbox()
            gtk_widget_set_hexpand(spacer, 1)
            UI.append(header, spacer)
        }
        rangePicker = dropdown(HistoryRange.allCases.map { tr($0.rawValue) })
        gtk_widget_set_size_request(rangePicker, 130, -1)
        UI.append(header, UI.label(tr("Periodo"), [], wrap: false), rangePicker)

        fromButton = gtk_menu_button_new()!
        untilButton = gtk_menu_button_new()!
        dates = UI.hbox(spacing: 8)
        UI.append(dates, UI.label(tr("Desde"), [], wrap: false), fromButton, UI.label(tr("Hasta"), [], wrap: false), untilButton)
        gtk_widget_set_visible(dates, 0)

        signalRow = UI.hbox(spacing: 8)
        UI.append(signalRow, UI.label(tr("Señal"), [], wrap: false))
        gtk_widget_set_visible(signalRow, 0)
        errorLabel = UI.label("", ["warning"])
        gtk_widget_set_visible(errorLabel, 0)
        body = UI.vbox(spacing: 8)
        UI.append(widget, header, dates, signalRow, errorLabel, body)

        on(rangePicker, "notify::selected") { [weak self] _ in
            guard let self, !self.updatingPickers else { return }
            let index = Int(gtk_drop_down_get_selected(cast(self.rangePicker)))
            guard HistoryRange.allCases.indices.contains(index) else { return }
            self.range = HistoryRange.allCases[index]
            self.limit = 30
            gtk_widget_set_visible(self.dates, self.range == .dates ? 1 : 0)
            self.restart()
        }
        datePopover(fromButton, date: { [weak self] in self?.fromTime ?? .now }) { [weak self] date in
            guard let self else { return }
            self.fromTime = min(date, self.untilTime)
            self.restart()
        }
        datePopover(untilButton, date: { [weak self] in self?.untilTime ?? .now }) { [weak self] date in
            guard let self else { return }
            self.untilTime = max(date, self.fromTime)
            self.restart()
        }
        // Query the local database only while the panel is on screen. A rebuilt panel
        // keeps showing the last data until the query finishes.
        on(widget, "map") { [weak self] in
            self?.mapped = true
            self?.restart(keepingContent: true)
        }
        on(widget, "unmap") { [weak self] in
            self?.mapped = false
            self?.task?.cancel()
        }
        updatingPickers = true
        gtk_drop_down_set_selected(cast(rangePicker), guint(HistoryRange.allCases.firstIndex(of: state.range) ?? 0))
        updatingPickers = false
        gtk_widget_set_visible(dates, state.range == .dates ? 1 : 0)
        updateDateLabels()
        if !signals.isEmpty { renderSignals() }
        renderBody()
        // The panel lives as long as its widget.
        let holder = Unmanaged.passRetained(self).toOpaque()
        g_object_set_data_full(UnsafeMutablePointer<GObject>(OpaquePointer(widget)), "merche-history", holder) { data in
            Unmanaged<HistoryController>.fromOpaque(data!).release()
        }
    }

    private func restart(keepingContent: Bool = false) {
        task?.cancel()
        guard mapped else { return }
        updateDateLabels()
        if !keepingContent || period == nil {
            isLoading = true
            period = nil
            renderBody()
        }
        let query = (signal: signalID, range: range, from: fromTime, until: untilTime, limit: limit, received: receivedSignals)
        task = Task { [weak self] in await self?.update(query) }
    }

    private func update(_ query: (signal: Int64?, range: HistoryRange, from: Date, until: Date, limit: Int, received: Set<String>?)) async {
        var revision = -1
        var nextUpdate = Date.distantPast
        while !Task.isCancelled {
            let now = Date.now
            if revision != store.historyRevision || now >= nextUpdate {
                let current = store.historyRevision
                do {
                    let saved = try await store.telemetryHistory.signals(for: vehicle)
                    let array = saved.filter { query.received?.contains($0.branch + "/" + $0.key) ?? true }
                    try Task.checkCancellation()
                    signals = array
                    renderSignals()
                    let chosen = array.first { $0.id == query.signal }
                        ?? array.first { $0.key == initialKey }
                        ?? array.first { $0.key == "soc" } ?? array.first
                    if signalID != chosen?.id {
                        signalID = chosen?.id
                        limit = 30
                        expanded = false
                        renderSignals()
                        return restart()
                    }
                    if let chosen {
                        let interval = query.range.bounds(now: now, fromTime: query.from, untilTime: query.until)
                        let loaded = try await store.telemetryHistory.loadPeriod(chosen, range: interval, changeLimit: query.limit,
                                                                                 receivedOnly: query.received != nil)
                        try Task.checkCancellation()
                        period = loaded
                    }
                    revision = current
                    failure = nil
                    nextUpdate = [.all, .dates].contains(query.range) ? .distantFuture : now.addingTimeInterval(30)
                } catch {
                    if Task.isCancelled { return }
                    failure = error.localizedDescription
                    nextUpdate = now.addingTimeInterval(10)
                    revision = current
                }
                isLoading = false
                renderBody()
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    // MARK: - Rendering

    private func renderSignals() {
        let ids = signals.map(\.id)
        if ids != listedSignals {
            listedSignals = ids
            if let signalPicker { gtk_box_remove(cast(signalRow), signalPicker) }
            let picker = dropdown(signals.map(\.label))
            gtk_widget_set_hexpand(picker, 1)
            on(picker, "notify::selected") { [weak self] _ in
                guard let self, !self.updatingPickers else { return }
                let index = Int(gtk_drop_down_get_selected(cast(picker)))
                guard self.signals.indices.contains(index), self.signals[index].id != self.signalID else { return }
                self.signalID = self.signals[index].id
                self.limit = 30
                self.expanded = false
                self.restart()
            }
            signalPicker = picker
            UI.append(signalRow, picker)
        }
        gtk_widget_set_visible(signalRow, signals.isEmpty ? 0 : 1)
        if let signalPicker, let index = signals.firstIndex(where: { $0.id == signalID }) {
            updatingPickers = true
            gtk_drop_down_set_selected(cast(signalPicker), guint(index))
            updatingPickers = false
        }
    }

    private func renderBody() {
        UI.clear(body)
        if let error = store.historyError, error != failure {
            gtk_label_set_text(cast(errorLabel), "⚠ " + error)
            gtk_widget_set_visible(errorLabel, 1)
        } else {
            gtk_widget_set_visible(errorLabel, 0)
        }
        if let failure {
            UI.append(body, centered(UI.label(failure, ["dim-label"])))
        } else if isLoading {
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(cast(spinner))
            UI.append(body, centered(spinner))
        } else if let period, let signal = signals.first(where: { $0.id == signalID }), !period.changes.isEmpty {
            if !period.points.isEmpty, let first = period.changes.first, row(first, signal).enumValue == nil {
                UI.append(body, HistoryChart(period: period, signal: signal).retained)
                let expander = gtk_expander_new(tr("Lecturas recibidas"))!
                gtk_expander_set_expanded(cast(expander), expanded ? 1 : 0)
                on(expander, "notify::expanded") { [weak self] _ in
                    self?.expanded = gtk_expander_get_expanded(cast(expander)) != 0
                }
                gtk_expander_set_child(cast(expander), changes(period, signal))
                UI.append(body, expander)
            } else {
                UI.append(body, changes(period, signal))
            }
        } else {
            let text = signals.isEmpty ? tr("Todavía no hay lecturas guardadas.") : tr("Sin lecturas en este periodo.")
            let label = UI.label(text, ["dim-label"])
            gtk_widget_set_margin_top(label, 12)
            gtk_widget_set_margin_bottom(label, 12)
            UI.append(body, centered(label))
        }
    }

    private func row(_ change: HistoryChange, _ signal: HistorySignal) -> SignalRow {
        SignalRow(key: signal.key, kind: signal.branch == "VEP" ? "VehicleAttributeStatus" : Schema.catalog[signal.key],
                  branch: signal.branch, value: change.value)
    }

    private func changes(_ period: HistoryPeriod, _ signal: HistorySignal) -> Widget {
        let list = UI.vbox(spacing: 6)
        gtk_widget_set_margin_top(list, 6)
        let locale = Language.current.locale
        for change in period.changes {
            let line = UI.hbox(spacing: 12)
            let date = UI.label(change.timestamp.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale)),
                                ["dim-label", "numeric"], wrap: false)
            gtk_widget_set_hexpand(date, 1)
            let sample = row(change, signal)
            let value: Widget
            if let level = sample.displayState?.levelColor {
                value = UI.label("", ["numeric"], wrap: false)
                let filled = (1...level.total).map { $0 <= level.position ? "<span foreground=\"\(hex(level.color))\">●</span>" : "<span alpha=\"25%\">●</span>" }
                gtk_label_set_markup(cast(value), level.name.markupEscaped + "  " + filled.joined())
            } else {
                value = UI.label(sample.summary, ["numeric"], wrap: sample.reading?.durationText != nil)
                gtk_label_set_xalign(cast(value), 1)
                gtk_label_set_justify(cast(value), GTK_JUSTIFY_RIGHT)
            }
            UI.append(line, date, value)
            UI.append(list, line)
        }
        if period.hasMoreChanges {
            let more = UI.button(tr("Mostrar más lecturas")) { [weak self] in
                guard let self else { return }
                self.limit += 30
                self.expanded = true
                self.restart()
            }
            gtk_widget_set_halign(more, GTK_ALIGN_START)
            UI.append(list, more)
        }
        return list
    }

    private func updateDateLabels() {
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.current.locale)
        gtk_menu_button_set_label(cast(fromButton), fromTime.formatted(style))
        gtk_menu_button_set_label(cast(untilButton), untilTime.formatted(style))
    }

    private func centered(_ child: Widget) -> Widget {
        gtk_widget_set_halign(child, GTK_ALIGN_CENTER)
        return child
    }
}

// MARK: - Helpers

private extension HistoryChart {
    /// The chart's widget. The controller keeps the chart alive while it's shown.
    var retained: Widget {
        let holder = Unmanaged.passRetained(self).toOpaque()
        g_object_set_data_full(UnsafeMutablePointer<GObject>(OpaquePointer(widget)), "merche-chart", holder) { data in
            Unmanaged<HistoryChart>.fromOpaque(data!).release()
        }
        return widget
    }
}

@MainActor private func dropdown(_ items: [String]) -> Widget {
    var names = items.map { UnsafePointer(strdup($0)) } + [nil]
    let dropdown = gtk_drop_down_new_from_strings(&names)!
    names.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
    gtk_widget_set_valign(dropdown, GTK_ALIGN_CENTER)
    return dropdown
}

private func hex(_ color: Color) -> String {
    func channel(_ value: Double) -> String { String(format: "%02X", Int((min(max(value, 0), 1) * 255).rounded())) }
    return "#" + channel(color.red) + channel(color.green) + channel(color.blue)
}

/// A calendar with hour and minute fields, like a SwiftUI DatePicker with date and time.
@MainActor private func datePopover(_ button: Widget, date: @escaping @MainActor () -> Date,
                                    changed: @escaping @MainActor (Date) -> Void) {
    let calendar = gtk_calendar_new()!
    let hour = gtk_spin_button_new_with_range(0, 23, 1)!
    let minute = gtk_spin_button_new_with_range(0, 59, 1)!
    for spin in [hour, minute] {
        gtk_spin_button_set_wrap(cast(spin), 1)
        gtk_editable_set_width_chars(cast(spin), 2)
    }
    let time = UI.hbox(spacing: 6)
    gtk_widget_set_halign(time, GTK_ALIGN_CENTER)
    UI.append(time, UI.label(tr("Hora"), ["dim-label"], wrap: false), hour, UI.label(":", [], wrap: false), minute)
    let content = UI.vbox(spacing: 10)
    UI.margins(content, 6)
    UI.append(content, calendar, time)
    let popover = gtk_popover_new()!
    gtk_popover_set_child(cast(popover), content)
    gtk_menu_button_set_popover(cast(button), popover)

    var syncing = false
    func load() {
        syncing = true
        let current = date()
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: current)
        if let zone = g_time_zone_new_local(), let day = g_date_time_new(zone, Int32(parts.year ?? 2000), Int32(parts.month ?? 1),
                                                                             Int32(parts.day ?? 1), 0, 0, 0) {
            gtk_calendar_select_day(cast(calendar), day)
            g_date_time_unref(day)
            g_time_zone_unref(zone)
        }
        gtk_spin_button_set_value(cast(hour), Double(parts.hour ?? 0))
        gtk_spin_button_set_value(cast(minute), Double(parts.minute ?? 0))
        syncing = false
    }
    func store() {
        guard !syncing, let day = gtk_calendar_get_date(cast(calendar)) else { return }
        defer { g_date_time_unref(day) }
        var parts = DateComponents()
        parts.year = Int(g_date_time_get_year(day))
        parts.month = Int(g_date_time_get_month(day))
        parts.day = Int(g_date_time_get_day_of_month(day))
        parts.hour = Int(gtk_spin_button_get_value_as_int(cast(hour)))
        parts.minute = Int(gtk_spin_button_get_value_as_int(cast(minute)))
        if let chosen = Calendar.current.date(from: parts) { changed(chosen) }
    }
    on(popover, "show") { load() }
    on(calendar, "day-selected") { store() }
    on(hour, "value-changed") { store() }
    on(minute, "value-changed") { store() }
}
#endif
