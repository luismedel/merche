#if os(Linux)
import CAdwaita
import Foundation

/// The form for a command's parameters and PIN, like CommandForm in Merche/ControlsView.swift,
/// with the pickers from Merche/CommandPickers.swift. Sliders, text fields and check boxes update
/// in place; menus and buttons that change which fields apply rebuild the fields.
@MainActor
final class ControlsForm {
    let vehicle: Vehicle
    let control: CommandDefinition
    let capability: CommandCapability
    let revision: UUID
    private let contract: CommandContract
    private let account: String?
    private let uncertain: Bool
    private let schedule: CommandSchedule?
    private weak var store: GarageStore?
    private let onClose: () -> Void

    private let dialog: Widget
    private let dynamic = UI.vbox(spacing: 12)
    /// Stays in the permanent layout below the fields, so a rebuild never frees it.
    private let inputErrorLabel = UI.label("", ["dim-label"])
    private let pinHint = UI.label(tr("El PIN debe tener cuatro cifras."), ["caption", "dim-label"])
    private var pinEntry: Widget?
    private var profileToggle: Widget?
    private var sendButton: Widget!

    private final class Row {
        let id = UUID()
        var values: [String: String] = [:]
        init(_ values: [String: String] = [:]) { self.values = values }
    }
    private var rows = [Row()]
    private var pin = ""
    private var confirmsProfile = false
    private var options: [VehicleUpdates.Option]?
    private var updatesError: String?
    /// Number pickers showing "Otro valor…", by row and field.
    private var customNumbers: Set<String> = []
    private var refreshers: [() -> Void] = []
    private var rebuildPending = false
    private var closed = false

    private var fullProfile: Bool { control.id == "WEEK_PROFILE_CONFIGURE_V2" }
    private var isUpdate: Bool { control.id.hasPrefix("REMOTE_UPDATE_") }
    private var adjustsPositions: Bool {
        ["WINDOWS_MOVE", "SUNROOF_MOVE", "WINDOWS_BLIND_MOVE", "SUNROOF_BLIND_MOVE"].contains(control.id)
    }
    private var waiting: Bool { isUpdate && options == nil && updatesError == nil }
    private var data: [[String: String]] { rows.map(\.values) }

    private var inputError: String? {
        do {
            _ = try contract.encodedParameters(data, capability: capability)
            return nil
        } catch { return error.localizedDescription }
    }

    private var ready: Bool {
        !waiting && options?.isEmpty != true && (!fullProfile || confirmsProfile)
            && contract.supportsPIN(contract.requiresPIN ? pin : nil) && inputError == nil
    }

    init(store: GarageStore, parent: Widget?, vehicle: Vehicle, account: String?, control: CommandDefinition, contract: CommandContract,
         capability: CommandCapability, revision: UUID, uncertain: Bool, schedule: CommandSchedule?, onClose: @escaping () -> Void) {
        self.store = store
        self.vehicle = vehicle
        self.account = account
        self.control = control
        self.contract = contract
        self.capability = capability
        self.revision = revision
        self.uncertain = uncertain
        self.schedule = schedule
        self.onClose = onClose
        dialog = cast(adw_dialog_new())!
        adw_dialog_set_title(cast(dialog), control.title)
        adw_dialog_set_content_width(cast(dialog), 490)
        adw_dialog_set_child(cast(dialog), layout())
        on(dialog, "closed") { [weak self] in self?.finish() }
        rebuild()
        adw_dialog_present(cast(dialog), parent)
        if isUpdate { fetchUpdates() }
    }

    /// The dialog and its validation message, for tests.
    var widget: Widget { dialog }
    var validationLabel: Widget { inputErrorLabel }

    /// Chooses a value for a field of the first entry, as its picker does.
    func choose(_ fieldID: String, _ value: String) {
        guard let row = rows.first, let field = contract.offered(capability).first(where: { $0.0.id == fieldID })?.0 else { return }
        set(row, field, value, rebuild: true)
    }

    func close() {
        guard !closed else { return }
        adw_dialog_force_close(cast(dialog))
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        pin = ""
        onClose()
    }

    // MARK: - Layout

    private func layout() -> Widget {
        let box = UI.vbox(spacing: 14)
        UI.margins(box, 24)
        let title = UI.hbox(spacing: 10)
        UI.append(title, ControlsPage.pictogram(control, side: 25), UI.label(control.title, ["title-2"]))
        UI.append(box, title)
        UI.append(box, UI.label([vehicle.name, vehicle.licensePlate ?? vehicle.id, account].compactMap { $0 }.joined(separator: " · "),
                                ["heading"]))
        for text in warnings() { UI.append(box, UI.label(text, [])) }
        gtk_widget_set_visible(inputErrorLabel, 0)
        UI.append(box, dynamic, inputErrorLabel)

        if fullProfile {
            let toggle = gtk_check_button_new_with_label(tr("Sustituir el perfil semanal completo por estas entradas"))!
            on(toggle, "toggled") { [weak self] in
                guard let self else { return }
                self.confirmsProfile = gtk_check_button_get_active(cast(toggle)) != 0
                self.refresh()
            }
            profileToggle = toggle
            UI.append(box, toggle)
        }
        if contract.requiresPIN {
            UI.append(box, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
            let row = UI.hbox(spacing: 8)
            let name = UI.iconLabel("system-lock-screen-symbolic", tr("PIN de Mercedes me"))
            gtk_widget_set_hexpand(name, 1)
            let entry = gtk_password_entry_new()!
            gtk_widget_set_size_request(entry, 112, -1)
            gtk_editable_set_max_width_chars(cast(entry), 6)
            gtk_password_entry_set_show_peek_icon(cast(entry), 0)
            Self.setPlaceholder(entry, tr("4 cifras"))
            gtk_widget_set_tooltip_text(entry, tr("PIN de Mercedes me"))
            on(entry, "changed") { [weak self] in
                guard let self else { return }
                self.pin = String(cString: gtk_editable_get_text(cast(entry)))
                self.refresh()
            }
            on(entry, "activate") { [weak self] in self?.send() }
            pinEntry = entry
            UI.append(row, name, entry)
            UI.append(box, row, pinHint)
        }

        let buttons = UI.hbox(spacing: 8)
        gtk_widget_set_halign(buttons, GTK_ALIGN_END)
        let cancel = UI.button(tr("Cancelar")) { [weak self] in self?.close() }
        sendButton = UI.button(control.title, ["suggested-action"]) { [weak self] in self?.send() }
        UI.append(buttons, cancel, sendButton)
        UI.append(box, buttons)
        return box
    }

    private static func setPlaceholder(_ entry: Widget, _ text: String) {
        var value = GValue()
        g_value_init(&value, GType(16 << 2)) // G_TYPE_STRING
        g_value_set_string(&value, text)
        g_object_set_property(UnsafeMutablePointer<GObject>(OpaquePointer(entry)), "placeholder-text", &value)
        g_value_unset(&value)
    }

    private func warnings() -> [String] {
        var texts: [String] = []
        if uncertain { texts.append(tr("La orden anterior sigue sin confirmación. Comprueba el estado del vehículo antes de enviar otra.")) }
        switch control.id {
        case "WEEK_PROFILE_CONFIGURE": texts.append(tr("Incluye todas las salidas semanales que quieras conservar."))
        case "DOORS_LOCK", "DOORS_UNLOCK":
            if capability.parameters?.isEmpty != false { texts.append(tr("La orden se aplicará a todas las puertas.")) }
            if capability.capabilityInformation?.contains("DOUBLE_DOOR_LOCK") == true {
                texts.append(tr("Este vehículo dispone de doble bloqueo."))
            }
        case _ where adjustsPositions && (capability.parameters?.count ?? 0) > 1:
            texts.append(tr("Elige al menos una posición."))
        case "ENGINE_START":
            texts.append(tr("Antes de arrancar, comprueba que el vehículo está estacionado al aire libre y que el entorno está despejado."))
        case "CHILDPRESENCEDETECTION_DEACTIVATEALARM":
            texts.append(tr("Comprueba el habitáculo antes de desactivar el aviso de presencia infantil."))
        case "INTERIOR_MONITORING_TAKE_PICTURE", "EXTERIOR_MONITORING_TAKE_PICTURE", "CHILDPRESENCEDETECTION_TAKEPICTURE":
            texts.append(tr("La foto no se descarga en este equipo."))
        default: break
        }
        return texts
    }

    // MARK: - State

    private func fetchUpdates() {
        guard let center = store?.controls else { return }
        let id = vehicle.id, revision = revision, control = control.id
        Task { @MainActor [weak self] in
            do {
                let found = try await center.updates(vehicle: id, revision: revision, control: control)
                self?.options = found
            } catch {
                if !Task.isCancelled { self?.updatesError = error.localizedDescription }
            }
            self?.rebuild()
        }
    }

    /// Updates validation, the send button and pickers in place after a value changes.
    private func refresh() {
        guard !closed else { return }
        for refresher in refreshers { refresher() }
        // Validation applies only while the form shows fields.
        let error = waiting || options?.isEmpty == true || contract.offered(capability).isEmpty ? nil : inputError
        gtk_label_set_text(cast(inputErrorLabel), error ?? "")
        gtk_widget_set_visible(inputErrorLabel, error != nil && data.contains { !$0.isEmpty } ? 1 : 0)
        gtk_widget_set_visible(pinHint, !pin.isEmpty && !contract.supportsPIN(pin) && pin.count >= 4 ? 1 : 0)
        if let profileToggle { gtk_check_button_set_active(cast(profileToggle), confirmsProfile ? 1 : 0) }
        gtk_widget_set_sensitive(sendButton, ready ? 1 : 0)
    }

    /// Stores a value. `rebuild` redraws the fields, for changes that show or hide fields.
    private func set(_ row: Row, _ field: CommandField, _ value: String, rebuild: Bool) {
        let prefix = CommandContract.schedulePrefix
        if field.id == prefix + "ACTION", value != "ACTIVATE" {
            row.values = row.values.filter { $0.key == prefix + "TIMER_ID" }
        }
        row.values[field.id] = value.isEmpty ? nil : value
        changed(rebuild: rebuild)
    }

    private func changed(rebuild: Bool) {
        if fullProfile { confirmsProfile = false }
        if rebuild { scheduleRebuild() } else { refresh() }
    }

    /// Rebuilds on the next idle, so a menu or button isn't destroyed inside its own signal.
    private func scheduleRebuild() {
        guard !rebuildPending else { return }
        rebuildPending = true
        onIdle { [weak self] in
            self?.rebuildPending = false
            self?.rebuild()
        }
    }

    private func send() {
        guard !closed, ready, let center = store?.controls else { return }
        let value = contract.requiresPIN ? pin : nil
        pin = ""
        if let pinEntry { gtk_editable_set_text(cast(pinEntry), "") }
        let rows = data, control = control, capability = capability, id = vehicle.id, revision = revision
        close()
        Task { await center.send(control, capability: capability, rows: rows, vehicle: id, revision: revision, pin: value) }
    }

    // MARK: - Fields

    private func rebuild() {
        guard !closed else { return }
        // Move keyboard focus off the fields before destroying them. With GTK 4.14 and
        // libadwaita 1.5, the dialog can otherwise keep a destroyed field as its focus.
        if let root = gtk_widget_get_root(dynamic), let focus = gtk_root_get_focus(root), gtk_widget_is_ancestor(focus, dynamic) != 0 {
            gtk_root_set_focus(root, nil)
        }
        UI.clear(dynamic)
        refreshers = []
        if waiting {
            let row = UI.hbox(spacing: 8)
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(cast(spinner))
            UI.append(row, spinner, UI.label(tr("Consultando actualizaciones…"), []))
            UI.append(dynamic, row)
        } else if options?.isEmpty == true {
            UI.append(dynamic, UI.label(tr("Sin actualizaciones pendientes para esta acción."), []))
        } else {
            if ["REMOTE_UPDATE_INSTALLATION", "REMOTE_UPDATE_START"].contains(control.id) {
                UI.append(dynamic, UI.label(tr("Comprueba la actualización seleccionada y las indicaciones del vehículo antes de continuar."), []))
            }
            if let updatesError {
                UI.append(dynamic, UI.label(tr("No se pudo consultar la lista. %@ Introduce el identificador de Mercedes me.", updatesError), []))
            }
            let fields = contract.offered(capability)
            if !fields.isEmpty {
                let scroll = gtk_scrolled_window_new()!
                gtk_scrolled_window_set_policy(cast(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
                gtk_scrolled_window_set_max_content_height(cast(scroll), 300)
                gtk_scrolled_window_set_propagate_natural_height(cast(scroll), 1)
                gtk_scrolled_window_set_child(cast(scroll), form(fields))
                UI.append(dynamic, scroll)
            }
        }
        refresh()
    }

    private func form(_ fields: [(CommandField, CommandParameter)]) -> Widget {
        let box = UI.vbox(spacing: 12)
        gtk_widget_set_margin_end(box, 6)
        let pairs = CompositeCommandTime.pairs(fields)
        let groupedMinutes = Set(pairs.values.map(\.minute))
        let visibleItems = fields.filter { !groupedMinutes.contains($0.0.id) }
        let prefix = CommandContract.schedulePrefix
        if let schedule, data == [[:]] {
            if fullProfile {
                UI.append(box, UI.button(tr("Copiar perfiles recibidos (%@)", schedule.entries.count)) { [weak self] in
                    guard let self else { return }
                    self.rows = schedule.entries.map { Row($0) }
                    self.changed(rebuild: true)
                })
            } else {
                let list = UI.vbox(spacing: 2)
                let menu = gtk_menu_button_new()!
                gtk_menu_button_set_label(cast(menu), tr("Editar un horario recibido"))
                gtk_widget_set_halign(menu, GTK_ALIGN_START)
                let popover = gtk_popover_new()!
                for values in schedule.entries {
                    let id = values[prefix + "TIMER_ID"] ?? ""
                    let status = values[prefix + "ACTION"] == "ACTIVATE" ? tr("Activo") : tr("Desactivado")
                    let item = UI.button(tr("Horario %@ · %@", id, status), ["flat"]) { [weak self] in
                        gtk_popover_popdown(cast(popover))
                        guard let self else { return }
                        self.rows = [Row(values)]
                        self.changed(rebuild: true)
                    }
                    UI.append(list, item)
                }
                gtk_popover_set_child(cast(popover), list)
                gtk_menu_button_set_popover(cast(menu), popover)
                UI.append(box, menu)
            }
            if let time = schedule.readingDate {
                UI.append(box, UI.label(tr("Lectura del vehículo · ") + formattedDate(time), ["caption", "dim-label"]))
            }
        }
        for row in rows {
            let action = row.values[prefix + "ACTION"]
            for (field, parameter) in visibleItems where !field.id.hasPrefix(prefix) || field.isRequired || action == "ACTIVATE" {
                if let options, ["PKG_ID", "CAMPAIGN_ID"].contains(field.id) {
                    let choices = [("", tr("Elegir…"))] + options.map { option in
                        (option.id, option.title.map { $0 + " · " + option.id } ?? option.id)
                    }
                    UI.append(box, labelled(tr("Actualización"), dropdown(choices, selected: row.values[field.id] ?? "") { [weak self] value in
                        self?.set(row, field, value, rebuild: true)
                    }))
                } else if let pair = pairs[field.id] {
                    let picker = timePicker(name: field.name, options: pair.options, empty: tr("Elegir…"),
                                            text: pair.read(row.values)) { [weak self] text in
                        guard let self else { return }
                        pair.write(text, in: &row.values)
                        self.changed(rebuild: true)
                    }
                    UI.append(box, labelled(field.name, picker))
                } else if case .roof = field.kind {
                    UI.append(box, adjustment(row, field, parameter, optional: true))
                } else if field.usesNumericAdjustment {
                    UI.append(box, adjustment(row, field, parameter, optional: fields.count > 1 && !field.isRequired))
                } else {
                    let requiresTime = field.id == "DEPARTURE_TIME" && CommandContract.requiresDepartureTime(row.values)
                    let optional = fields.count > 1 && !field.isRequired && !field.id.hasPrefix(prefix)
                        && field.dictionary == nil && !requiresTime
                    UI.append(box, formField(row, field, parameter, optional: optional))
                }
            }
            if rows.count > 1 {
                let id = row.id
                let remove = UI.button(tr("Quitar entrada")) { [weak self] in
                    guard let self else { return }
                    self.rows.removeAll { $0.id == id }
                    self.changed(rebuild: true)
                }
                gtk_widget_set_halign(remove, GTK_ALIGN_START)
                UI.append(box, remove, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
            }
        }
        if contract.group != nil, rows.count < 64 {
            let add = UI.button(tr("Añadir entrada")) { [weak self] in
                guard let self else { return }
                self.rows.append(Row())
                self.changed(rebuild: true)
            }
            gtk_widget_set_halign(add, GTK_ALIGN_START)
            UI.append(box, add)
        }
        return box
    }

    private func labelled(_ name: String, _ control: Widget) -> Widget {
        let box = UI.vbox(spacing: 4)
        UI.append(box, UI.label(name, ["heading"]), control)
        return box
    }

    /// CommandFormField on macOS.
    private func formField(_ row: Row, _ field: CommandField, _ parameter: CommandParameter, optional: Bool) -> Widget {
        let current = row.values[field.id] ?? ""
        let indicatesOptional: Bool = {
            guard optional else { return false }
            switch field.kind {
            case .identifier: return true
            case .integer: return NumericCommandOptions(field: field, parameter: parameter).values.isEmpty
            default: return false
            }
        }()
        let box = UI.vbox(spacing: 4)
        UI.append(box, UI.label(field.name + (indicatesOptional ? tr(" (opcional)") : ""), ["heading"]))
        if case .multiple = field.kind {
            let options = field.options(parameter)
            let flow = gtk_flow_box_new()!
            gtk_flow_box_set_selection_mode(cast(flow), GTK_SELECTION_NONE)
            gtk_flow_box_set_homogeneous(cast(flow), 1)
            gtk_flow_box_set_max_children_per_line(cast(flow), 3)
            for option in options {
                let check = gtk_check_button_new_with_label(Self.label(option))!
                gtk_check_button_set_active(cast(check), current.components(separatedBy: ",").contains(option) ? 1 : 0)
                gtk_widget_set_size_request(check, 136, -1)
                on(check, "toggled") { [weak self] in
                    guard let self else { return }
                    var chosen = Set((row.values[field.id] ?? "").components(separatedBy: ","))
                    if gtk_check_button_get_active(cast(check)) != 0 { chosen.insert(option) } else { chosen.remove(option) }
                    self.set(row, field, options.filter(chosen.contains).joined(separator: ","), rebuild: false)
                }
                gtk_flow_box_append(cast(flow), check)
            }
            UI.append(box, flow)
        } else if field.id == "SCHEDULE_TYPE" {
            let choices = [("", tr("Sin cambiar"))] + field.options(parameter).map { ($0, Self.label($0)) }
            UI.append(box, segmented(choices, selected: current) { [weak self] value in self?.set(row, field, value, rebuild: true) })
        } else if field.dictionary != nil {
            let choices = [("", field.isRequired ? tr("Elegir…") : tr("Sin cambiar"))] + field.options(parameter).map { ($0, Self.label($0)) }
            UI.append(box, dropdown(choices, selected: current) { [weak self] value in self?.set(row, field, value, rebuild: true) })
        } else if case .date = field.kind {
            UI.append(box, alertEndTime(row, field, parameter))
        } else if case .time = field.kind {
            UI.append(box, timePicker(name: field.name, options: CommandTimes(field: field, parameter: parameter),
                                      empty: optional ? tr("Sin cambiar") : tr("Elegir…"), text: current) { [weak self] text in
                self?.set(row, field, text, rebuild: true)
            })
        } else if case .identifier = field.kind {
            let entry = gtk_entry_new()!
            gtk_editable_set_text(cast(entry), current)
            gtk_widget_set_tooltip_text(entry, field.name)
            on(entry, "changed") { [weak self] in
                self?.set(row, field, String(cString: gtk_editable_get_text(cast(entry))), rebuild: false)
            }
            UI.append(box, entry)
        } else {
            numberPicker(box, row, field, parameter, empty: optional ? tr("Sin cambiar") : tr("Elegir…"))
        }
        return box
    }

    // MARK: - Pickers

    /// A menu of values with their labels, like a SwiftUI menu Picker.
    private func dropdown(_ choices: [(value: String, label: String)], selected: String,
                          onChange: @escaping @MainActor (String) -> Void) -> Widget {
        var names = choices.map { UnsafePointer(strdup($0.label)) } + [nil]
        let dropdown = gtk_drop_down_new_from_strings(&names)!
        names.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
        gtk_drop_down_set_selected(cast(dropdown), guint(choices.firstIndex { $0.value == selected } ?? 0))
        gtk_widget_set_halign(dropdown, GTK_ALIGN_START)
        on(dropdown, "notify::selected") { _ in
            let index = Int(gtk_drop_down_get_selected(cast(dropdown)))
            guard choices.indices.contains(index), choices[index].value != selected else { return }
            onChange(choices[index].value)
        }
        return dropdown
    }

    /// Linked toggle buttons, like a segmented SwiftUI Picker.
    private func segmented(_ choices: [(value: String, label: String)], selected: String,
                           onChange: @escaping @MainActor (String) -> Void) -> Widget {
        let box = UI.hbox(spacing: 0, ["linked"])
        gtk_widget_set_halign(box, GTK_ALIGN_START)
        var group: Widget?
        for choice in choices {
            let button = gtk_toggle_button_new_with_label(choice.label)!
            UI.style(button, ["caption"])
            if let group { gtk_toggle_button_set_group(cast(button), cast(group)) }
            group = group ?? button
            gtk_toggle_button_set_active(cast(button), choice.value == selected ? 1 : 0)
            on(button, "toggled") {
                guard gtk_toggle_button_get_active(cast(button)) != 0, choice.value != selected else { return }
                onChange(choice.value)
            }
            UI.append(box, button)
        }
        return box
    }

    /// A minus or plus button that moves to an adjacent value, like CommandStepButton.
    private func step(_ forward: Bool, name: String, destination: String?, label: String,
                      onChange: @escaping @MainActor (String) -> Void) -> Widget {
        let action = (forward ? tr("Aumentar") : tr("Disminuir")) + " · " + name
        let button = UI.button(forward ? "+" : "−", ["merche-step"]) {
            if let destination { onChange(destination) }
        }
        gtk_widget_set_tooltip_text(button, destination == nil ? action : action + " · " + label)
        gtk_widget_set_sensitive(button, destination == nil ? 0 : 1)
        gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
        return button
    }

    /// Hour and minute menus with step buttons, like CommandTimePicker.
    private func timePicker(name: String, options: CommandTimes, empty: String, text: String,
                            onChange: @escaping @MainActor (String) -> Void) -> Widget {
        let hour = Int(text.prefix(2)), minute = Int(text.suffix(2))
        let box = UI.hbox(spacing: 5, ["numeric"])
        let previous = options.adjacentTime(to: text, forward: false)
        let next = options.adjacentTime(to: text, forward: true)
        UI.append(box, step(false, name: name, destination: previous, label: previous ?? "", onChange: onChange))
        let hours = [("", empty)] + options.hours.map { (String($0), Self.twoDigits($0)) }
        let hourMenu = dropdown(hours, selected: hour.map(String.init) ?? "") { value in
            onChange(Int(value).map { options.selection(hour: $0, minute: minute) } ?? "")
        }
        gtk_widget_set_size_request(hourMenu, 120, -1)
        gtk_widget_set_tooltip_text(hourMenu, name + tr(", hora"))
        let minutes: [(String, String)] = hour.map { h in (options.minutes[h] ?? []).map { (String($0), Self.twoDigits($0)) } }
            ?? [("", tr("Minutos"))]
        let minuteMenu = dropdown(minutes, selected: minute.map(String.init) ?? "") { value in
            if let hour { onChange(options.selection(hour: hour, minute: Int(value))) }
        }
        gtk_widget_set_size_request(minuteMenu, 90, -1)
        gtk_widget_set_tooltip_text(minuteMenu, name + tr(", minutos"))
        gtk_widget_set_sensitive(minuteMenu, hour == nil ? 0 : 1)
        UI.append(box, hourMenu, UI.label(":", [], wrap: false), minuteMenu,
                  step(true, name: name, destination: next, label: next ?? "", onChange: onChange))
        gtk_widget_set_sensitive(box, options.hours.isEmpty ? 0 : 1)
        return box
    }

    private static func twoDigits(_ value: Int) -> String { value < 10 ? "0\(value)" : String(value) }

    /// The speed alert's end time, like AlertEndTimePicker: a date and time with quick choices.
    private func alertEndTime(_ row: Row, _ field: CommandField, _ parameter: CommandParameter) -> Widget {
        func endTime(in minutes: Int) -> String? {
            let timestamp = Int(Date().timeIntervalSince1970) + minutes * 60
            // When the service accepts only whole minutes, use the minute shown in the picker.
            return [timestamp, timestamp / 60 * 60].map(String.init).first { (try? field.number($0, for: parameter)) != nil }
        }
        if (row.values[field.id] ?? "").isEmpty, let initial = endTime(in: 60) { row.values[field.id] = initial }
        func date() -> Date {
            Date(timeIntervalSince1970: Double(row.values[field.id] ?? "") ?? Date().addingTimeInterval(3600).timeIntervalSince1970)
        }
        let box = UI.vbox(spacing: 6)
        let menu = gtk_menu_button_new()!
        gtk_widget_set_halign(menu, GTK_ALIGN_START)
        gtk_widget_set_tooltip_text(menu, field.name)
        let popover = gtk_popover_new()!
        let editor = UI.vbox(spacing: 8)
        UI.margins(editor, 6)
        let calendar = gtk_calendar_new()!
        let clock = UI.hbox(spacing: 4)
        gtk_widget_set_halign(clock, GTK_ALIGN_CENTER)
        let hours = gtk_spin_button_new_with_range(0, 23, 1)!
        let minutes = gtk_spin_button_new_with_range(0, 59, 1)!
        for spin in [hours, minutes] { gtk_spin_button_set_wrap(cast(spin), 1) }
        UI.append(clock, hours, UI.label(":", [], wrap: false), minutes)
        UI.append(editor, calendar, clock)
        gtk_popover_set_child(cast(popover), editor)
        gtk_menu_button_set_popover(cast(menu), popover)

        var updating = false
        let show = {
            let current = date()
            gtk_menu_button_set_label(cast(menu), formattedDate(current))
            updating = true
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: current)
            if let local = g_date_time_new_local(Int32(parts.year ?? 2026), Int32(parts.month ?? 1), Int32(parts.day ?? 1), 0, 0, 0) {
                gtk_calendar_select_day(cast(calendar), local)
                g_date_time_unref(local)
            }
            gtk_spin_button_set_value(cast(hours), Double(parts.hour ?? 0))
            gtk_spin_button_set_value(cast(minutes), Double(parts.minute ?? 0))
            updating = false
        }
        refreshers.append(show)
        let edited: @MainActor () -> Void = { [weak self] in
            guard let self, !updating, let day = gtk_calendar_get_date(cast(calendar)) else { return }
            defer { g_date_time_unref(day) }
            var parts = DateComponents()
            parts.year = Int(g_date_time_get_year(day))
            parts.month = Int(g_date_time_get_month(day))
            parts.day = Int(g_date_time_get_day_of_month(day))
            parts.hour = Int(gtk_spin_button_get_value_as_int(cast(hours)))
            parts.minute = Int(gtk_spin_button_get_value_as_int(cast(minutes)))
            guard let chosen = Calendar.current.date(from: parts) else { return }
            self.set(row, field, String(Int(chosen.timeIntervalSince1970)), rebuild: false)
        }
        on(calendar, "day-selected", edited)
        on(hours, "value-changed", edited)
        on(minutes, "value-changed", edited)

        let shortcuts = UI.hbox(spacing: 6)
        for minutes in [15, 30, 60, 120] {
            let button = UI.button(minutes < 60 ? tr("En %@ min", minutes) : tr("En %@ h", minutes / 60)) { [weak self] in
                guard let self, let value = endTime(in: minutes) else { return }
                self.set(row, field, value, rebuild: false)
            }
            gtk_widget_set_sensitive(button, endTime(in: minutes) == nil ? 0 : 1)
            UI.append(shortcuts, button)
        }
        UI.append(box, menu, shortcuts)
        return box
    }

    /// A value from a scale, like CommandAdjustmentPicker: percentages, roof positions,
    /// temperatures, durations and repetitions.
    private func adjustment(_ row: Row, _ field: CommandField, _ parameter: CommandParameter, optional: Bool) -> Widget {
        let options = NumericCommandOptions(field: field, parameter: parameter)
        let values = options.values
        let magnitude = CommandQuantity(field)
        let roof: Bool = { if case .roof = field.kind { return true }; return false }()
        let carWindow = field.id.hasPrefix("WINDOW_") && !field.id.hasSuffix("_BLIND")
        let empty = optional ? tr("Sin cambiar") : tr("Sin elegir")
        let roofPositions = [(value: "0", name: "Inclinado"), (value: "100", name: "Cerrado"), (value: "200", name: "Abierto")]
        func text() -> String { row.values[field.id] ?? "" }
        func roofPosition(_ value: String) -> String {
            if let position = roofPositions.first(where: { $0.value == value }) { return tr(position.name) }
            guard let number = Int(value) else { return empty }
            return number < 100 ? tr("Inclinación parcial") : tr("Apertura parcial")
        }
        func reading() -> String {
            let current = text()
            guard !current.isEmpty else { return empty }
            if let magnitude { return magnitude.label(current) }
            if roof { return roofPosition(current) }
            return current + (carWindow ? tr(" % de apertura") : " %")
        }
        func endpoint(_ value: String) -> String {
            if let magnitude { return magnitude.label(value) }
            if carWindow {
                if value == "0" { return tr("Cerrada (0 %)") }
                if value == "100" { return tr("Abierta (100 %)") }
            }
            return value + " %"
        }
        let change: @MainActor (String) -> Void = { [weak self] value in self?.set(row, field, value, rebuild: false) }

        let box = UI.vbox(spacing: 4)
        let header = UI.hbox(spacing: 6)
        let name = UI.label(field.name, ["heading"])
        gtk_widget_set_hexpand(name, 1)
        let value = UI.label("", ["numeric"], wrap: false)
        let remove = optional ? tr("Dejar sin cambiar") : tr("Quitar selección")
        let clear = UI.iconButton("window-close-symbolic", tooltip: remove) { change("") }
        UI.style(clear, ["flat", "circular"])
        UI.append(header, name, value, clear)
        UI.append(box, header)

        var scales: [(Widget, () -> Double)] = []
        var updating = false
        func scale(_ values: [String]) -> Widget {
            let scale = gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, 0, Double(values.count - 1), 1)!
            gtk_scale_set_draw_value(cast(scale), 0)
            gtk_widget_set_hexpand(scale, 1)
            gtk_widget_set_tooltip_text(scale, field.name)
            if values.count <= 11 {
                for index in values.indices { gtk_scale_add_mark(cast(scale), Double(index), GTK_POS_BOTTOM, nil) }
            }
            // Show the roof as closed initially without adding that value to the command.
            let start = roof ? Double(values.firstIndex(of: "100") ?? 0) : 0
            let position = { Double(values.firstIndex(of: text()) ?? Int(start)) }
            scales.append((scale, position))
            on(scale, "value-changed") {
                guard !updating else { return }
                let index = Int(gtk_range_get_value(cast(scale)).rounded())
                guard values.indices.contains(index), values[index] != text() else { return }
                change(values[index])
            }
            return scale
        }
        var choices: [(Widget, String)] = []
        func choice(_ title: String, _ option: String, tooltip: String? = nil) -> Widget {
            let button = gtk_toggle_button_new_with_label(title)!
            gtk_widget_set_hexpand(button, 1)
            if let tooltip { gtk_widget_set_tooltip_text(button, tooltip) }
            on(button, "toggled") { [weak self] in
                guard !updating else { return }
                // Clicking the selected choice keeps it selected.
                if option != text() { change(option) } else { self?.refresh() }
            }
            choices.append((button, option))
            return button
        }
        func endpointButton(_ option: String) -> Widget {
            let button = UI.button(endpoint(option), ["flat", "caption"]) { change(option) }
            gtk_widget_set_tooltip_text(button, field.name + ", " + endpoint(option))
            return button
        }
        var steps: [(Widget, Bool)] = []
        func stepButton(_ forward: Bool) -> Widget {
            let action = (forward ? tr("Aumentar") : tr("Disminuir")) + " · " + field.name
            let button = UI.button(forward ? "+" : "−", ["merche-step"]) {
                if let destination = options.adjacentNumber(to: text(), forward: forward) { change(destination) }
            }
            gtk_widget_set_tooltip_text(button, action)
            gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
            steps.append((button, forward))
            return button
        }

        if let firstValue = values.first, let lastValue = values.last {
            if let magnitude {
                let controls = UI.hbox(spacing: 6)
                UI.append(controls, stepButton(false))
                let shown = magnitude == .temperature ? options.temperatureScale(selection: text()) : values
                if magnitude == .temperature, shown.count > 1, let first = shown.first, let last = shown.last {
                    UI.append(controls, endpointButton(first), scale(shown), endpointButton(last))
                } else {
                    let row = UI.hbox(spacing: 4, ["linked"])
                    gtk_widget_set_hexpand(row, 1)
                    gtk_box_set_homogeneous(cast(row), 1)
                    for option in magnitude.shortcuts(shown) {
                        UI.append(row, choice(magnitude.label(option, brief: true), option, tooltip: field.name + ", " + magnitude.label(option)))
                    }
                    UI.append(controls, row)
                }
                UI.append(controls, stepButton(true))
                UI.append(box, controls)
            } else if roof {
                let shortcuts = values.count == 1 ? values : roofPositions.map(\.value).filter(values.contains)
                if !shortcuts.isEmpty {
                    let row = UI.hbox(spacing: 6)
                    gtk_box_set_homogeneous(cast(row), 1)
                    for option in shortcuts { UI.append(row, choice(roofPosition(option), option)) }
                    UI.append(box, row)
                }
                if values.count > 1 { UI.append(box, scale(values)) }
            } else if values.count == 1 {
                let only = endpointButton(firstValue)
                gtk_widget_set_halign(only, GTK_ALIGN_START)
                UI.append(box, only)
            } else {
                let controls = UI.hbox(spacing: 10)
                UI.append(controls, endpointButton(firstValue), scale(values), endpointButton(lastValue))
                UI.append(box, controls)
            }
        } else {
            UI.append(box, UI.label(tr("No hay valores disponibles."), ["dim-label"]))
        }

        func refreshAll() {
            let current = text()
            updating = true
            gtk_label_set_text(cast(value), reading())
            for name in ["accent", "dim-label", "heading"] { gtk_widget_remove_css_class(value, name) }
            UI.style(value, current.isEmpty ? ["dim-label"] : ["accent", "heading"])
            // Keep the button's space so the dialog doesn't change height.
            gtk_widget_set_opacity(clear, current.isEmpty ? 0 : 1)
            gtk_widget_set_can_target(clear, current.isEmpty ? 0 : 1)
            gtk_widget_set_can_focus(clear, current.isEmpty ? 0 : 1)
            for (scale, position) in scales {
                gtk_range_set_value(cast(scale), position())
                for name in ["dim-label"] { gtk_widget_remove_css_class(scale, name) }
                if current.isEmpty { UI.style(scale, ["dim-label"]) }
            }
            for (button, option) in choices { gtk_toggle_button_set_active(cast(button), option == current ? 1 : 0) }
            for (button, forward) in steps {
                gtk_widget_set_sensitive(button, options.adjacentNumber(to: current, forward: forward) == nil ? 0 : 1)
            }
            updating = false
        }
        refreshers.append(refreshAll)
        return box
    }

    /// A menu of numbers with an "other value" field, like CommandNumberPicker.
    private func numberPicker(_ box: Widget, _ row: Row, _ field: CommandField, _ parameter: CommandParameter, empty: String) {
        let options = NumericCommandOptions(field: field, parameter: parameter)
        let key = row.id.uuidString + field.id
        let custom = customNumbers.contains(key)
        let current = row.values[field.id] ?? ""
        func label(_ value: String) -> String {
            switch field.kind {
            case .hourOfDay, .minute: return value.count == 1 ? "0" + value : value
            default: return value
            }
        }
        if !options.values.isEmpty {
            var choices = [("", empty)] + options.values.map { ($0, label($0)) }
            if options.allowsOther { choices.append(("otro", tr("Otro valor…"))) }
            UI.append(box, dropdown(choices, selected: custom ? "otro" : current) { [weak self] value in
                guard let self else { return }
                if value == "otro" { self.customNumbers.insert(key) } else { self.customNumbers.remove(key) }
                self.set(row, field, value == "otro" ? "" : value, rebuild: true)
            })
        } else if !options.allowsOther {
            UI.append(box, UI.label(tr("No hay valores disponibles."), ["dim-label"]))
        }
        if options.allowsOther && (custom || options.values.isEmpty) {
            let entry = gtk_entry_new()!
            gtk_editable_set_text(cast(entry), current)
            gtk_entry_set_input_purpose(cast(entry), GTK_INPUT_PURPOSE_DIGITS)
            gtk_widget_set_tooltip_text(entry, field.name)
            var filtering = false
            on(entry, "changed") { [weak self] in
                guard let self, !filtering else { return }
                let typed = String(cString: gtk_editable_get_text(cast(entry)))
                let digits = String(typed.unicodeScalars.filter { (48...57).contains($0.value) })
                if digits != typed {
                    filtering = true
                    gtk_editable_set_text(cast(entry), digits)
                    filtering = false
                }
                self.set(row, field, digits, rebuild: false)
            }
            UI.append(box, entry)
            let bounds = [
                parameter.minValue.map { tr("Mínimo ") + formattedNumber($0) }, parameter.maxValue.map { tr("Máximo ") + formattedNumber($0) },
                parameter.steps.map { tr("Paso ") + formattedNumber($0) },
            ].compactMap { $0 }
            if !bounds.isEmpty { UI.append(box, UI.label(bounds.joined(separator: " · "), ["caption", "dim-label"])) }
        }
    }

    private static func label(_ value: String) -> String {
        let names = [
            "TRUE": "Sí", "FALSE": "No", "NOW": "Ahora", "IMMEDIATE": "Inmediata", "DEPARTURE": "A la salida",
            "DEPARTURE_WEEKLY": "Según el perfil semanal", "DISABLED": "Desactivada", "SINGLE_DEPARTURE": "Salida única",
            "WEEKLY_DEPARTURE": "Salidas semanales", "START": "Iniciar", "STOP": "Detener", "PAUSE": "Pausar",
            "RESUME": "Reanudar",
            "DEFAULT": "Predeterminado", "INSTANT": "Inmediato", "DEFAULT_CHARGEPROGRAM": "Predeterminado",
            "HOME_CHARGEPROGRAM": "En casa", "WORK_CHARGEPROGRAM": "En el trabajo", "MONDAY": "Lunes", "TUESDAY": "Martes",
            "WEDNESDAY": "Miércoles", "THURSDAY": "Jueves", "FRIDAY": "Viernes", "SATURDAY": "Sábado", "SUNDAY": "Domingo",
            "FRONT_LEFT": "Delantera izquierda", "FRONT_RIGHT": "Delantera derecha", "FRONT_CENTER": "Delantera central",
            "REAR_LEFT": "Trasera izquierda", "REAR_RIGHT": "Trasera derecha", "REAR_CENTER": "Trasera central",
            "REAR_2_LEFT": "Tercera fila izquierda", "REAR_2_RIGHT": "Tercera fila derecha",
            "REAR_2_CENTER": "Tercera fila central",
            "LIGHT_ONLY": "Sólo luces", "HORN_ONLY": "Sólo claxon", "LIGHT_AND_HORN": "Luces y claxon",
            "LIGHT_OFF": "Apagadas", "DIPPED_HEAD_LIGHT": "Luces de cruce", "WARNING_LIGHT": "Intermitentes de emergencia",
            "HORN_OFF": "Apagado", "HORN_LOW_VOLUME": "Volumen bajo", "HORN_HIGH_VOLUME": "Volumen alto",
            "NO_SELECTION": "Sin horario", "TIME_1": "Primer horario", "TIME_2": "Segundo horario", "TIME_3": "Tercer horario",
            "TRUNK": "Maletero", "FUEL_FLAP": "Tapa de combustible", "CHARGE_FLAP": "Tapa de carga",
            "CHARGE_COUPLER": "Conector de carga",
            "STANDARD_MODE": "Normal", "BAGGAGE_MODE": "Equipaje", "EXECUTIVE_MODE": "Ejecutivo",
            "PEOPLE_AND_BAGGAGE_MODE": "Pasajeros y equipaje",
            "ACTIVATE": "Activar", "DEACTIVATE": "Desactivar", "DELETE": "Eliminar",
            "RECURRING": "Semanal", "NON_RECURRING": "Una vez", "NON_RECURRING_AUTO_DELETE": "Una vez y eliminar",
        ]
        return names[value].map(tr) ?? value
    }
}
#endif
