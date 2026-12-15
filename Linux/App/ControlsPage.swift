#if os(Linux)
import CAdwaita
import Foundation

/// The Controls page, like ControlsPanel in Merche/ControlsView.swift and the Controls
/// section of MainView in Merche/MercheApp.swift. Command forms open in ControlsForm.
@MainActor
final class ControlsPage {
    let widget: Widget
    weak var main: MainWindow?
    private let content = UI.vbox(spacing: 16)
    private var renderedKey = ""
    private(set) var form: ControlsForm?

    init() {
        widget = UI.page(content)
        // Command buttons use the regular weight and compact height of the macOS buttons.
        UI.loadStyles("""
            .merche-command { font-weight: normal; padding: 2px 10px; min-height: 30px; }
            .merche-step { min-width: 22px; padding: 2px 8px; font-weight: normal; }
            """)
    }

    /// Called when the selected vehicle or the connection changes.
    func vehicleChanged() {
        renderedKey = ""
        form?.close()
    }

    /// Renders the page for the selected vehicle. Called on every store or controls change while visible.
    func render(_ vehicle: Vehicle) {
        guard let main else { return }
        validateForm()
        let key = Self.key(main, vehicle, compact: false)
        guard key != renderedKey else { return }
        renderedKey = key
        // Rebuilding moves the focus, and the scrolled window would follow it.
        let adjustment = gtk_scrolled_window_get_vadjustment(cast(widget))
        let offset = gtk_adjustment_get_value(adjustment)
        defer {
            gtk_adjustment_set_value(adjustment, offset)
            onIdle { gtk_adjustment_set_value(adjustment, offset) }
        }
        UI.clear(content)
        let store = main.store
        if store.selectedAccount?.isConnected == true {
            renderPanel(main, vehicle)
        } else if store.source == .service {
            if store.selectedAccount?.isConnecting == true {
                let box = UI.vbox(spacing: 12)
                gtk_widget_set_halign(box, GTK_ALIGN_CENTER)
                gtk_widget_set_valign(box, GTK_ALIGN_CENTER)
                gtk_widget_set_vexpand(box, 1)
                let spinner = gtk_spinner_new()!
                gtk_spinner_start(cast(spinner))
                UI.append(box, spinner, UI.label(tr("Conectando con Mercedes me…"), ["dim-label"], wrap: false))
                UI.append(content, box)
            } else {
                UI.append(content, Self.emptyState(tr("Mandos sin conexión"),
                                                   description: tr("Pulsa Actualizar para volver a conectar con Mercedes me.")))
            }
        } else {
            let close = UI.button(tr("Cerrar archivo y volver a Mercedes me"), ["pill"]) { [weak main] in main?.closeFile() }
            gtk_widget_set_halign(close, GTK_ALIGN_CENTER)
            UI.append(content, Self.emptyState(tr("Archivo de solo lectura"), child: close))
        }
    }

    private func renderPanel(_ main: MainWindow, _ v: Vehicle) {
        let center = main.store.controls
        let visible = Self.visibleControls(center, compact: false)
        if let activity = center.activity[v.id] {
            let card = UI.card()
            UI.append(card, Self.activity(activity, compact: false))
            UI.append(content, card)
        }
        if center.isLoading {
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(cast(spinner))
            gtk_widget_set_size_request(spinner, 24, 24)
            gtk_widget_set_tooltip_text(spinner, tr("Consultando disponibilidad"))
            gtk_widget_set_halign(spinner, GTK_ALIGN_CENTER)
            gtk_widget_set_valign(spinner, GTK_ALIGN_CENTER)
            gtk_widget_set_vexpand(spinner, 1)
            gtk_widget_set_margin_top(spinner, 80)
            UI.append(content, spinner)
        } else if let failure = center.failure {
            UI.append(content, Self.emptyState(tr("Disponibilidad desconocida"), description: failure))
        } else if visible.isEmpty && center.queried {
            UI.append(content, Self.emptyState(tr("Sin mandos disponibles")))
        } else if !visible.isEmpty {
            if !center.connected {
                UI.append(content, UI.iconLabel("network-offline-symbolic",
                                                tr("Canal desconectado. Pulsa Actualizar para volver a conectar."), ["dim-label"]))
            }
            let groups = visible.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
            for group in groups {
                let card = UI.card(spacing: 8)
                UI.append(card, UI.label(tr(group), ["heading"]))
                if let row = Self.reading(group, vehicle: v.id, data: main.store.data), let time = row.reading?.observedAt {
                    UI.append(card, UI.label(row.title + " · " + row.summary + " · " + formattedDate(time), ["dim-label"]))
                }
                let flow = gtk_flow_box_new()!
                gtk_flow_box_set_selection_mode(cast(flow), GTK_SELECTION_NONE)
                gtk_flow_box_set_homogeneous(cast(flow), 1)
                gtk_flow_box_set_min_children_per_line(cast(flow), 1)
                gtk_flow_box_set_max_children_per_line(cast(flow), 4)
                gtk_flow_box_set_column_spacing(cast(flow), 8)
                gtk_flow_box_set_row_spacing(cast(flow), 8)
                for control in visible where control.group == group {
                    if let button = Self.button(main, v, control, compact: false) { gtk_flow_box_append(cast(flow), button) }
                }
                UI.append(card, flow)
                UI.append(content, card)
            }
        }
    }

    /// The compact row of quick actions that the Summary page shows, like
    /// `ControlsPanel(compact: true)` on macOS, or nil when there are none.
    static func compactBar(main: MainWindow, vehicle: Vehicle) -> Widget? {
        main.controls.validateForm()
        guard main.store.selectedAccount?.isConnected == true else { return nil }
        let center = main.store.controls
        let visible = visibleControls(center, compact: true)
        let activity = center.activity[vehicle.id]
        guard !visible.isEmpty || activity != nil else { return nil }
        let box = UI.vbox(spacing: 8)
        if !visible.isEmpty {
            // Packed to the start, like the HStack on macOS.
            let row = UI.hbox(spacing: 8)
            gtk_widget_set_halign(row, GTK_ALIGN_START)
            for control in visible {
                if let button = button(main, vehicle, control, compact: true) { UI.append(row, button) }
            }
            UI.append(box, row)
        }
        if let activity { UI.append(box, Self.activity(activity, compact: true)) }
        return box
    }

    // MARK: - Commands

    private static func visibleControls(_ center: VehicleControls, compact: Bool) -> [CommandDefinition] {
        let catalog = CommandDefinition.all.filter { control in
            guard let capability = center.availableCommands[control.id] else { return false }
            return CommandContract.contracts[control.id]?.supports(capability) == true
        }
        guard compact else { return catalog }
        let preferredControls = ["ZEV_PRECONDITIONING_START", "AUXHEAT_START", "BATTERY_MAX_SOC_CONFIGURE", "DOORS_LOCK", "SIGPOS_START"]
        return preferredControls.compactMap { id in catalog.first { $0.id == id } }.prefix(3).map { $0 }
    }

    private static func button(_ main: MainWindow, _ v: Vehicle, _ control: CommandDefinition, compact: Bool) -> Widget? {
        let center = main.store.controls
        guard let capability = center.availableCommands[control.id] else { return nil }
        let label = UI.hbox(spacing: 7)
        let text = UI.label(control.title, [])
        gtk_widget_set_hexpand(text, compact ? 0 : 1)
        // Bound the natural width so every group gets the same columns, like LazyVGrid(minimum: 210).
        if !compact { gtk_label_set_max_width_chars(cast(text), 18) }
        UI.append(label, pictogram(control, side: 20), text)
        let button = gtk_button_new()!
        UI.style(button, ["merche-command"])
        gtk_button_set_child(cast(button), label)
        if !compact { gtk_widget_set_size_request(button, 210, -1) }
        gtk_widget_set_sensitive(button, center.connected && center.activity[v.id]?.pending != true ? 1 : 0)
        if compact && !center.connected {
            gtk_widget_set_tooltip_text(button, tr("Pulsa Actualizar para conectar el canal del vehículo."))
        }
        on(button, "clicked") { [weak main] in
            guard let main else { return }
            main.controls.open(control, capability: capability, vehicle: v, compact: compact)
        }
        return button
    }

    /// The command's icon, or the Mercedes star for commands without one.
    static func pictogram(_ control: CommandDefinition, side: Int32) -> Widget {
        Assets.icon(control.icon ?? .mercedesStar, size: side, control.icon == nil ? ["dim-label"] : [])
    }

    /// Sends simple commands directly and opens a form for the others, as macOS does.
    func open(_ control: CommandDefinition, capability: CommandCapability, vehicle v: Vehicle, compact: Bool) {
        guard let main else { return }
        let center = main.store.controls
        guard center.vehicle == v.id, center.connected else { return }
        let revision = center.revision
        let uncertain = center.activity[v.id]?.uncertain == true
        if compact, !uncertain, control.id == "ZEV_PRECONDITIONING_START",
           let contract = CommandContract.contracts[control.id],
           (try? contract.content([["TYPE": "NOW"]], capability: capability)) != nil {
            Task { await center.send(control, capability: capability, rows: [["TYPE": "NOW"]], vehicle: v.id, revision: revision) }
        } else if !uncertain,
                  ["AUXHEAT_START", "AUXHEAT_STOP", "HVBATTERY_START_CONDITIONING", "HVBATTERY_STOP_CONDITIONING", "SPEEDALERT_STOP"]
                      .contains(control.id),
                  capability.parameters?.isEmpty != false {
            Task { await center.send(control, capability: capability, rows: [[:]], vehicle: v.id, revision: revision) }
        } else if let contract = CommandContract.contracts[control.id] {
            form?.close()
            // The Summary page's quick actions don't offer received schedules, as on macOS.
            let schedule = compact ? nil : CommandSchedule(vehicle: v.id, data: main.store.data, capability: capability)
            let account = main.store.account(for: v.id)?.name
            form = ControlsForm(store: main.store, parent: main.window, vehicle: v, account: account, control: control, contract: contract,
                                capability: capability, revision: revision, uncertain: uncertain, schedule: schedule) { [weak self] in
                self?.form = nil
            }
        }
    }

    /// Each account session has its own VehicleControls, and store.controls changes with the
    /// selected vehicle, so follow the current one and redraw when its state changes.
    /// Closes the form when its command, the connection or the vehicle changes.
    func validateForm() {
        guard let form, let center = main?.store.controls else { return }
        if center.vehicle != form.vehicle.id || center.revision != form.revision || !center.connected
            || center.availableCommands[form.control.id] != form.capability {
            form.close()
        }
    }

    // MARK: - Activity

    /// The status of the last command, like CommandActivity in Merche/CommandGraphics.swift.
    static func activity(_ activity: VehicleControls.Activity, compact: Bool) -> Widget {
        let box = UI.hbox(spacing: 10)
        if activity.pending {
            let icons = UI.hbox(spacing: 4)
            gtk_widget_set_valign(icons, GTK_ALIGN_CENTER)
            let animate = ControlsAnimation.animationsEnabled
            if animate && activity.transmitted && !activity.animations.isEmpty {
                for animation in activity.animations {
                    UI.append(icons, ControlsAnimation.widget(animation, side: compact ? 22 : 36))
                }
            } else if !animate {
                UI.append(icons, pictogram(activity.control, side: 22))
            } else {
                let spinner = gtk_spinner_new()!
                gtk_spinner_start(cast(spinner))
                UI.append(icons, spinner)
            }
            UI.append(box, icons)
        }
        if compact {
            UI.append(box, UI.label(activity.name + " · " + activity.text, ["caption"]))
        } else {
            let text = UI.vbox(spacing: 2)
            gtk_widget_set_valign(text, GTK_ALIGN_CENTER)
            UI.append(text, UI.label(activity.name, ["heading"]), UI.label(activity.text, []))
            UI.append(box, text)
        }
        return box
    }

    // MARK: - Helpers

    /// The latest reading that describes a group, like ControlsPanel.reading on macOS.
    private static func reading(_ group: String, vehicle: String, data: Snapshot) -> SignalRow? {
        let keys: [String]
        switch group {
        case "Carga y batería": keys = ["max_soc", "chargingactive", "soc"]
        case "Acceso y aperturas": keys = ["doorlockstatusvehicle"]
        case "Climatización": keys = ["precond_state", "precond_active"]
        case "Protección y cámaras": keys = ["theft_alarm_active"]
        case "Motor y equipamiento": keys = ["engine_state"]
        default: return nil
        }
        for key in keys {
            let typed = SignalRow(key: key, kind: Schema.catalog[key], branch: "Tipada", value: data.statusByVehicle[vehicle]?[key])
            let vep = SignalRow(key: key, kind: "VehicleAttributeStatus", branch: "VEP", value: data.vepByVehicle?[vehicle]?[key])
            let received = [typed, vep].filter { $0.received && $0.reading?.observedAt != nil }
            if let last = received.max(by: { ($0.reading?.observedAt ?? .distantPast) < ($1.reading?.observedAt ?? .distantPast) }) {
                return last
            }
        }
        return nil
    }

    /// Everything the page shows, so it only rebuilds when something visible changes
    /// and running animations aren't restarted by unrelated telemetry.
    private static func key(_ main: MainWindow, _ v: Vehicle, compact: Bool) -> String {
        let store = main.store
        let center = store.controls
        var parts = [v.id, String(describing: store.source), Language.current.rawValue, String(Assets.isDark),
                     String(store.selectedAccount?.isConnected == true), String(store.selectedAccount?.isConnecting == true),
                     String(center.connected), String(center.isLoading), center.failure ?? "", String(center.queried),
                     center.vehicle ?? ""]
        parts += center.availableCommands.keys.sorted().map { $0 + String(describing: center.availableCommands[$0]!) }
        if let a = center.activity[v.id] {
            parts += [a.request.uuidString, a.text, String(a.pending), String(a.transmitted)]
        }
        for group in Set(CommandDefinition.all.map(\.group)).sorted() {
            if let row = reading(group, vehicle: v.id, data: store.data) {
                parts.append(row.summary + (row.reading?.observedAt.map { String($0.timeIntervalSince1970) } ?? ""))
            }
        }
        return parts.joined(separator: "|")
    }

    static func emptyState(_ title: String, description: String? = nil, child: Widget? = nil) -> Widget {
        let page = adw_status_page_new()!
        adw_status_page_set_title(cast(page), title)
        if let description { adw_status_page_set_description(cast(page), description.markupEscaped) }
        if let child { adw_status_page_set_child(cast(page), child) }
        gtk_widget_set_vexpand(page, 1)
        UI.style(page, ["compact"])
        return page
    }
}
#endif
