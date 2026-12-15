#if os(Linux)
import CAdwaita
import Foundation

/// The Linux main window, laid out like Merche/MercheApp.swift on macOS: vehicles in
/// the sidebar, and for the selected vehicle a header band with its details and the
/// Summary, Controls and Telemetry pages. Each page lives in its own file.
@MainActor
final class MainWindow {
    let window: Widget
    /// The simulated store with MERCHE_DEMO, otherwise the real one.
    let store = DemoService.makeStore() ?? GarageStore()
    /// With MERCHE_DEMO, its sessions stay in memory: see DemoService.makeStore.
    let access = MercedesSignIn()

    /// The preferences of the open store: the demo's own with MERCHE_DEMO, otherwise the user's.
    private(set) static var preferences = UserDefaults.standard

    /// Mirrors macOS's debug mode: the Advanced setting, or MERCHE_DEBUG.
    static var debug: Bool { debugging(in: preferences) }

    static func debugging(in defaults: UserDefaults) -> Bool {
        ProcessInfo.processInfo.environment["MERCHE_DEBUG"] != nil || defaults.bool(forKey: "modoDepuracion")
    }

    /// Whether the sidebar names each vehicle's account, as the General setting chooses.
    static func showsAccount(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: "mostrarCuenta") as? Bool ?? true
    }

    private let toasts: Widget
    private let vehicleList: Widget
    private let vehiclesHeading: Widget
    private let footer: Widget
    private let spinner: Widget
    private let refreshButton: Widget
    private let networkButton: Widget
    private let band: Widget
    private let pages: Widget
    private let empty: Widget
    private(set) var section = "resumen"
    /// The Summary/Controls/Telemetry switcher. It outlives band rebuilds, so a click
    /// never destroys the button being clicked.
    private let switcher: Widget
    private var sectionButtons: [(name: String, button: Widget)] = []
    private var updatingSwitcher = false

    let overview: OverviewPage
    let controls: ControlsPage
    let telemetry: TelemetryPage

    private var observers: [ObservationToken] = []
    private var controlsObserver: (id: ObjectIdentifier, token: ObservationToken)?
    private var renderPending = false
    private var listedVehicles: [String] = []
    private var bandKey = ""
    private var rowVehicles: [UnsafeMutableRawPointer: String] = [:]
    private var updatingSelection = false
    private var vehicleTasks: (key: String, tasks: [Task<Void, Never>])?

    init(application: UnsafeMutablePointer<AdwApplication>) {
        Self.preferences = store.defaults
        SettingsWindow.applyAppearance(store.defaults)
        window = adw_application_window_new(cast(application))!
        gtk_window_set_title(cast(window), "Merche")
        gtk_window_set_default_size(cast(window), 1140, 770)
        gtk_widget_set_size_request(window, 840, 575)

        // Sidebar: vehicles, then the data source or the Mercedes me accounts.
        vehiclesHeading = UI.label(tr("Vehículos"), ["caption-heading", "dim-label"], wrap: false)
        gtk_widget_set_margin_start(vehiclesHeading, 18)
        gtk_widget_set_margin_top(vehiclesHeading, 6)
        vehicleList = gtk_list_box_new()!
        UI.style(vehicleList, ["navigation-sidebar"])
        footer = UI.hbox(spacing: 10, ["merche-sidebar-footer"])
        let sidebarScroll = gtk_scrolled_window_new()!
        let sidebarContent = UI.vbox(spacing: 4)
        UI.append(sidebarContent, vehiclesHeading, vehicleList)
        gtk_scrolled_window_set_child(cast(sidebarScroll), sidebarContent)
        gtk_widget_set_vexpand(sidebarScroll, 1)
        let sidebarBox = UI.vbox()
        UI.append(sidebarBox, sidebarScroll, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL), footer)
        let sidebarHeader = adw_header_bar_new()!
        adw_header_bar_set_show_title(cast(sidebarHeader), 0)
        let sidebarView = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(sidebarView), sidebarHeader)
        adw_toolbar_view_set_content(cast(sidebarView), sidebarBox)

        // Content: header bar, the vehicle band and the pages.
        spinner = gtk_spinner_new()!
        refreshButton = UI.iconButton("view-refresh-symbolic", tooltip: tr("Actualizar")) {}
        networkButton = UI.iconButton("network-transmit-receive-symbolic", tooltip: tr("Llamadas de red")) {}
        // The vehicle band and the toolbar buttons share one draggable row, like the unified
        // toolbar on macOS, instead of a separate header bar above the band.
        band = UI.vbox()
        gtk_widget_set_hexpand(band, 1)
        let buttons = UI.hbox(spacing: 6)
        gtk_widget_set_valign(buttons, GTK_ALIGN_START)
        gtk_widget_set_margin_top(buttons, 6)
        gtk_widget_set_margin_end(buttons, 6)
        let menu = Self.menuButton()
        for button in [networkButton, refreshButton, menu] { UI.style(button, ["flat"]) }
        UI.append(buttons, spinner, networkButton, refreshButton, menu, gtk_window_controls_new(GTK_PACK_END))
        let topRow = UI.hbox(spacing: 0, ["merche-top-row"])
        UI.append(topRow, band, buttons)
        let contentHeader = gtk_window_handle_new()!
        gtk_window_handle_set_child(cast(contentHeader), topRow)

        switcher = UI.hbox(spacing: 0, ["linked"])
        g_object_ref_sink(UnsafeMutableRawPointer(switcher))
        gtk_widget_set_valign(switcher, GTK_ALIGN_CENTER)
        overview = OverviewPage()
        controls = ControlsPage()
        telemetry = TelemetryPage()
        empty = UI.vbox()
        gtk_widget_set_vexpand(empty, 1)
        pages = gtk_stack_new()!
        gtk_stack_add_named(cast(pages), overview.widget, "resumen")
        gtk_stack_add_named(cast(pages), controls.widget, "mandos")
        gtk_stack_add_named(cast(pages), telemetry.widget, "telemetria")
        gtk_stack_add_named(cast(pages), empty, "vacio")

        let contentView = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(contentView), contentHeader)
        adw_toolbar_view_set_top_bar_style(cast(contentView), ADW_TOOLBAR_RAISED_BORDER)
        adw_toolbar_view_set_content(cast(contentView), pages)

        let split = adw_navigation_split_view_new()!
        adw_navigation_split_view_set_min_sidebar_width(cast(split), 185)
        adw_navigation_split_view_set_max_sidebar_width(cast(split), 300)
        adw_navigation_split_view_set_sidebar(cast(split), adw_navigation_page_new(sidebarView, "Merche"))
        adw_navigation_split_view_set_content(cast(split), adw_navigation_page_new(contentView, "Merche"))
        toasts = adw_toast_overlay_new()!
        adw_toast_overlay_set_child(cast(toasts), split)
        adw_application_window_set_content(cast(window), toasts)

        overview.main = self
        controls.main = self
        telemetry.main = self
        connectSignals()
        buildSwitcher()
        observers = [store.objectWillChange.observe { [weak self] in MainActor.assumeIsolated { self?.scheduleRender() } },
                     access.objectWillChange.observe { [weak self] in MainActor.assumeIsolated { self?.scheduleRender() } }]
        // The band picks its layout from the width, so check it again when the window resizes.
        on(window, "notify::default-width") { [weak self] _ in self?.scheduleRender() }
        on(window, "notify::maximized") { [weak self] _ in self?.scheduleRender() }
        updateThemeClass()
        on(adw_style_manager_get_default(), "notify::dark") { [weak self] _ in
            self?.updateThemeClass()
            self?.scheduleRender(force: true)
        }
        render()
    }

    /// Some colours differ between light and dark, as the macOS views switch on colorScheme.
    private func updateThemeClass() {
        if Assets.isDark { gtk_widget_add_css_class(window, "merche-dark") } else { gtk_widget_remove_css_class(window, "merche-dark") }
    }

    func start(importing file: URL?) {
        gtk_window_present(cast(window))
        if let file {
            importSnapshot(file)
        } else {
            access.restore(in: store)
        }
    }

    /// Selects a vehicle by plate or identifier, and a page by name.
    func show(vehicle: String?, page: String?) {
        if let vehicle, let match = store.garage.vehicles.first(where: { $0.licensePlate == vehicle || $0.identifiers.contains(vehicle) }) {
            store.selected = match.id
        }
        if let page { select(section: page) }
    }

    func select(section name: String) {
        guard section != name else { return }
        section = name
        syncSwitcher()
        scheduleRender()
    }

    private func buildSwitcher() {
        var group: Widget?
        for (name, title) in [("resumen", tr("Resumen")), ("mandos", tr("Mandos")), ("telemetria", tr("Telemetría"))] {
            let button = gtk_toggle_button_new_with_label(title)!
            if let group { gtk_toggle_button_set_group(cast(button), cast(group)) }
            group = group ?? button
            on(button, "toggled") { [weak self] in
                guard let self, !self.updatingSwitcher, gtk_toggle_button_get_active(cast(button)) != 0 else { return }
                self.select(section: name)
            }
            sectionButtons.append((name, button))
            UI.append(switcher, button)
        }
        syncSwitcher()
    }

    private func syncSwitcher() {
        updatingSwitcher = true
        defer { updatingSwitcher = false }
        for (name, button) in sectionButtons {
            gtk_toggle_button_set_active(cast(button), name == section ? 1 : 0)
        }
        let titles = ["resumen": tr("Resumen"), "mandos": tr("Mandos"), "telemetria": tr("Telemetría")]
        for (name, button) in sectionButtons { gtk_button_set_label(cast(button), titles[name] ?? name) }
    }

    // MARK: - Actions

    func refresh() { Task { await store.refresh() } }

    func chooseSnapshot() {
        let dialog = gtk_file_dialog_new()!
        gtk_file_dialog_set_title(dialog, tr("Importar instantánea"))
        let filter = gtk_file_filter_new()!
        gtk_file_filter_set_name(filter, "JSON")
        gtk_file_filter_add_suffix(filter, "json")
        gtk_file_dialog_set_default_filter(dialog, filter)
        g_object_unref(filter)
        let callback = Unmanaged.passRetained(FileCallback { [weak self] path in self?.importSnapshot(URL(filePath: path)) }).toOpaque()
        gtk_file_dialog_open(dialog, cast(window), nil, { source, result, data in
            let callback = Unmanaged<FileCallback>.fromOpaque(data!).takeRetainedValue()
            var error: UnsafeMutablePointer<GError>?
            if let file = gtk_file_dialog_open_finish(OpaquePointer(source), result, &error) {
                defer { g_object_unref(file) }
                if let path = g_file_get_path(file) {
                    defer { g_free(path) }
                    let text = String(cString: path)
                    MainActor.assumeIsolated { callback.action(text) }
                }
            }
            if let error { g_error_free(error) }
            g_object_unref(source)
        }, callback)
    }

    func importSnapshot(_ url: URL) {
        do {
            try store.openSnapshot(url)
        } catch {
            toast(error.localizedDescription)
        }
    }

    /// Closes an imported snapshot and returns to Mercedes me, or to the simulated garage.
    func closeFile() {
        if DemoService.isActive {
            Task { await DemoService.closeFile(access: access) }
        } else {
            store.closeSnapshot(access: access)
        }
    }

    /// Connects the saved accounts again, or the simulated ones.
    func reconnect(_ id: String? = nil) {
        if DemoService.isActive {
            Task { await DemoService.connectAccounts() }
        } else if let id {
            Task { await access.recover(id, in: store) }
        } else {
            access.restore(in: store)
        }
    }

    /// Asks before signing out of the selected vehicle's account, as macOS does.
    func signOut() {
        guard let account = store.selectedAccount ?? store.accounts.first else {
            return showSettings(tab: "accounts")
        }
        confirmSignOut(account.id, name: account.name)
    }

    func confirmSignOut(_ id: String, name: String) {
        let dialog = adw_alert_dialog_new(tr("¿Cerrar sesión en «%@»?", name),
                                          tr("Se eliminarán el acceso guardado y la instantánea de esta cuenta. El histórico seguirá en este equipo."))!
        adw_alert_dialog_add_response(cast(dialog), "cancel", tr("Cancelar"))
        adw_alert_dialog_add_response(cast(dialog), "sign-out", tr("Cerrar sesión"))
        adw_alert_dialog_set_response_appearance(cast(dialog), "sign-out", ADW_RESPONSE_DESTRUCTIVE)
        adw_alert_dialog_set_close_response(cast(dialog), "cancel")
        on(dialog, "response") { [weak self] response in
            guard let self, let response, String(cString: response.assumingMemoryBound(to: CChar.self)) == "sign-out" else { return }
            self.access.signOut(in: self.store, account: id)
        }
        adw_dialog_present(cast(dialog), window)
    }

    func signIn() {
        // The demo never opens Mercedes me.
        guard !DemoService.isActive else { return toast(tr("En el modo de demostración no se puede entrar con Mercedes me.")) }
        MercedesBrowser.present = { [weak self] request in
            try await SignInWindow.present(request, parent: self?.window)
        }
        access.signIn(in: store)
    }

    func showAbout() {
        let about = adw_about_dialog_new()!
        adw_about_dialog_set_application_name(cast(about), "Merche")
        adw_about_dialog_set_version(cast(about), "0.2.0")
        adw_about_dialog_set_developer_name(cast(about), "Luis Medel")
        adw_about_dialog_set_comments(cast(about), tr("Cliente no oficial de Mercedes me. No está afiliado a Mercedes-Benz."))
        adw_about_dialog_set_license_type(cast(about), GTK_LICENSE_GPL_3_0_ONLY)
        adw_about_dialog_set_website(cast(about), "https://github.com/luismedel/merche")
        adw_dialog_present(cast(about), window)
    }

    func showSettings(tab: String = "general") { SettingsWindow.present(main: self, tab: tab) }
    func showTelemetryArchive() { HistoryPanel.presentArchive(main: self) }

    func shutdown() {
        vehicleTasks?.tasks.forEach { $0.cancel() }
        SnapshotStore.waitForWrites()
        store.telemetryHistory.waitForWrites()
        store.savePreferences()
        DemoService.finish()
    }

    func toast(_ text: String) {
        adw_toast_overlay_add_toast(cast(toasts), adw_toast_new(text))
    }

    private func connectSignals() {
        on(refreshButton, "clicked") { [weak self] in self?.refresh() }
        on(networkButton, "clicked") { [weak self] in
            guard let self else { return }
            NetworkLog.present(main: self)
        }
        on(vehicleList, "row-selected") { [weak self] row in
            guard let self, !self.updatingSelection, let row, let id = self.rowVehicles[row] else { return }
            self.store.selected = id
        }
    }

    private static func menuButton() -> Widget {
        let menu = g_menu_new()!
        let file = g_menu_new()!
        g_menu_append(file, tr("Importar instantánea…"), "app.import")
        g_menu_append(file, tr("Cerrar archivo"), "app.close-file")
        g_menu_append(file, tr("Histórico local de telemetría…"), "app.history")
        let account = g_menu_new()!
        g_menu_append(account, tr("Entrar con Mercedes me"), "app.sign-in")
        g_menu_append(account, tr("Cerrar sesión…"), "app.sign-out")
        let app = g_menu_new()!
        g_menu_append(app, tr("Ajustes…"), "app.preferences")
        g_menu_append(app, tr("Acerca de Merche"), "app.about")
        for section in [file, account, app] {
            g_menu_append_section(menu, nil, cast(section))
            g_object_unref(section)
        }
        let button = gtk_menu_button_new()!
        gtk_menu_button_set_icon_name(cast(button), "open-menu-symbolic")
        gtk_menu_button_set_menu_model(cast(button), cast(menu))
        g_object_unref(menu)
        return button
    }

    // MARK: - Rendering

    /// objectWillChange fires before the change, so render once the loop is idle.
    func scheduleRender(force: Bool = false) {
        if force { listedVehicles = []; bandKey = "" }
        guard !renderPending else { return }
        renderPending = true
        onIdle { [weak self] in
            self?.renderPending = false
            self?.render()
        }
    }

    private func render() {
        if let warning = store.warning {
            toast(warning)
            store.warning = nil
        }
        followControls()
        renderSidebar()
        startVehicleTasks()
        let connecting = store.isConnecting || (access.phase != nil && store.source != .empty)
        gtk_widget_set_visible(spinner, connecting ? 1 : 0)
        if connecting { gtk_spinner_start(cast(spinner)) } else { gtk_spinner_stop(cast(spinner)) }
        gtk_widget_set_visible(refreshButton, store.source == .service ? 1 : 0)
        gtk_widget_set_sensitive(refreshButton, store.isConnecting ? 0 : 1)
        gtk_widget_set_visible(networkButton, Self.debug && !store.accounts.isEmpty ? 1 : 0)

        guard let vehicle = store.vehicle else {
            gtk_widget_set_visible(band, 0)
            bandKey = ""
            renderEmptyState()
            gtk_stack_set_visible_child_name(cast(pages), "vacio")
            return
        }
        gtk_widget_set_visible(band, 1)
        renderBand(vehicle)
        gtk_stack_set_visible_child_name(cast(pages), section)
        // Live telemetry changes the store often, so rebuild only the page on screen.
        switch section {
        case "mandos": controls.render(vehicle)
        case "telemetria": telemetry.render(vehicle)
        default: overview.render(vehicle)
        }
    }

    /// Each account session has its own VehicleControls, so observe the current one.
    private func followControls() {
        let center = store.controls
        guard controlsObserver?.id != ObjectIdentifier(center) else { return }
        controlsObserver = (ObjectIdentifier(center), center.objectWillChange.observe { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRender() }
        })
    }

    private func renderSidebar() {
        let vehicles = store.garage.vehicles
        let showAccount = Self.showsAccount(in: store.defaults)
        let listing = vehicles.map { [$0.id, $0.licensePlate ?? $0.name, showAccount ? store.account(for: $0.id)?.name ?? "" : ""].joined(separator: "|") }
        updatingSelection = true
        defer { updatingSelection = false }
        if listing != listedVehicles {
            listedVehicles = listing
            gtk_list_box_remove_all(cast(vehicleList))
            rowVehicles = [:]
            for vehicle in vehicles {
                let box = UI.vbox(spacing: 3)
                gtk_widget_set_margin_top(box, 4)
                gtk_widget_set_margin_bottom(box, 4)
                UI.append(box, UI.label(vehicle.licensePlate ?? vehicle.name, ["heading"], wrap: false))
                if showAccount, let account = store.account(for: vehicle.id) {
                    UI.append(box, UI.label(account.name, ["dim-label", "caption"], wrap: false))
                }
                let row = gtk_list_box_row_new()!
                gtk_list_box_row_set_child(cast(row), box)
                gtk_list_box_append(cast(vehicleList), row)
                rowVehicles[UnsafeMutableRawPointer(row)] = vehicle.id
            }
        }
        gtk_label_set_text(cast(vehiclesHeading), tr("Vehículos"))
        gtk_widget_set_visible(vehiclesHeading, vehicles.isEmpty ? 0 : 1)
        let selectedRow = rowVehicles.first { $0.value == store.selected }?.key
        gtk_list_box_select_row(cast(vehicleList), selectedRow.flatMap(cast))
        renderFooter()
    }

    /// The sidebar footer: the open file, or Mercedes me with the account summary.
    private func renderFooter() {
        UI.clear(footer)
        if case .file(let name) = store.source {
            UI.append(footer, gtk_image_new_from_icon_name("text-x-generic-symbolic"))
            UI.append(footer, UI.label(name, []))
            return
        }
        let star = Assets.icon(ImageResource.mercedesStar, size: 24, ["dim-label"])
        let text = UI.vbox(spacing: 2)
        gtk_widget_set_hexpand(text, 1)
        UI.append(text, UI.label("Mercedes me", ["heading"], wrap: false), UI.label(accountSummary, ["caption", "dim-label"], wrap: false))
        let gear = UI.iconButton("emblem-system-symbolic", tooltip: tr("Gestionar cuentas de Mercedes me")) { [weak self] in
            self?.showSettings(tab: "accounts")
        }
        UI.style(gear, ["flat"])
        gtk_widget_set_valign(gear, GTK_ALIGN_CENTER)
        UI.append(footer, star, text, gear)
    }

    private var accountSummary: String {
        let total = store.accounts.count
        if store.accounts.contains(where: { $0.failure != nil }) { return tr("Revisar conexión") }
        if total == 0 { return tr("Gestionar cuentas") }
        return total == 1 ? tr("1 cuenta") : tr("%@ cuentas", total)
    }

    /// The band above the pages: model, plate, account, specification and the page switcher,
    /// over a faded family background, as VehicleSidebar draws it on macOS.
    private func renderBand(_ vehicle: Vehicle) {
        let options = store.accounts(for: vehicle.id)
        let key = [vehicle.id, store.account(for: vehicle.id)?.id ?? "", options.map(\.name).joined(separator: ","),
                   String(Assets.isDark), String(gtk_widget_get_width(band) / 40)].joined(separator: "|")
        // Rebuilding the band would reset the account picker and switcher while they're in use.
        guard key != bandKey else { return }
        bandKey = key
        UI.clear(band)
        let model = vehicle.model
        let content = UI.vbox(spacing: 6)
        gtk_widget_set_margin_start(content, 24)
        gtk_widget_set_margin_end(content, 24)
        gtk_widget_set_margin_top(content, 10)
        gtk_widget_set_margin_bottom(content, 14)
        let frame = UI.vbox()
        if let background = Assets.backgroundClass(VehicleFamily(vehicle).background) { UI.style(frame, [background]) }
        UI.append(frame, content)

        let titleRow = UI.hbox(spacing: 8)
        let title = UI.label(model.description, ["merche-vehicle-title"], wrap: false, selectable: true)
        gtk_label_set_ellipsize(cast(title), PANGO_ELLIPSIZE_END)
        gtk_widget_set_tooltip_text(title, model.description)
        UI.append(titleRow, title, VehicleDetailsPopover.button(vehicle))
        if let code = model.code {
            let label = UI.label(code, ["caption", "dim-label", "numeric"], wrap: false, selectable: true)
            gtk_widget_set_tooltip_text(label, tr("Código de modelo"))
            gtk_widget_set_valign(label, GTK_ALIGN_CENTER)
            UI.append(titleRow, label)
        }

        let plate = UI.hbox(spacing: 18)
        UI.append(plate, UI.label(vehicle.licensePlate ?? tr("Matrícula no disponible"), ["merche-plate"], wrap: false, selectable: true))
        if options.count > 1, let account = store.account(for: vehicle.id) {
            UI.append(plate, accountPicker(options: options.map { ($0.id, $0.name) }, selected: account.id, vehicle: vehicle.id))
        }
        let details = UI.hbox(spacing: 18)
        for (name, value) in [(tr("Acabado"), model.trimLevel), (tr("Color"), model.color), (tr("Tapicería"), model.upholstery)] {
            guard let value else { continue }
            let label = UI.label("", [], wrap: false, selectable: true)
            gtk_label_set_markup(cast(label), "<span alpha=\"60%\">\(name.markupEscaped)</span>  \(value.markupEscaped)")
            gtk_label_set_ellipsize(cast(label), PANGO_ELLIPSIZE_END)
            gtk_widget_set_tooltip_text(label, value)
            UI.append(details, label)
        }
        // Detach the persistent switcher from the previous band before placing it again.
        if let parent = gtk_widget_get_parent(switcher) { gtk_box_remove(cast(parent), switcher) }
        syncSwitcher()
        // Measure inside the window: detached widgets don't have their real fonts yet.
        UI.append(band, frame)
        UI.append(content, titleRow, plate, details)
        UI.append(titleRow, switcher)
        // Like ViewThatFits on macOS: the title with the switcher, then the plate with the details;
        // or when that doesn't fit, the title, the plate with the switcher, then the details.
        gtk_box_remove(cast(titleRow), switcher)
        var titleWidth: Int32 = 0, switcherWidth: Int32 = 0, natural: Int32 = 0
        gtk_widget_measure(titleRow, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
        titleWidth = natural
        gtk_widget_measure(switcher, GTK_ORIENTATION_HORIZONTAL, -1, nil, &natural, nil, nil)
        switcherWidth = natural
        let available = gtk_widget_get_width(band) - 48
        let spacer = UI.hbox()
        gtk_widget_set_hexpand(spacer, 1)
        var plateWidth: Int32 = 0, detailsWidth: Int32 = 0
        gtk_widget_measure(plate, GTK_ORIENTATION_HORIZONTAL, -1, nil, &plateWidth, nil, nil)
        gtk_widget_measure(details, GTK_ORIENTATION_HORIZONTAL, -1, nil, &detailsWidth, nil, nil)
        let wide = titleWidth + switcherWidth + 24 <= available && plateWidth + detailsWidth + 18 <= available
        if available <= 0 || wide {
            UI.append(titleRow, spacer, switcher)
            // Keep a reference while moving the row: removing it drops the box's reference.
            g_object_ref(UnsafeMutableRawPointer(details))
            gtk_box_remove(cast(content), details)
            UI.append(plate, details)
            g_object_unref(UnsafeMutableRawPointer(details))
        } else {
            UI.append(plate, spacer, switcher)
        }
    }

    private func accountPicker(options: [(id: String, name: String)], selected: String, vehicle: String) -> Widget {
        var names = options.map { UnsafePointer(strdup($0.name)) } + [nil]
        let dropdown = gtk_drop_down_new_from_strings(&names)!
        names.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
        gtk_drop_down_set_selected(cast(dropdown), guint(options.firstIndex { $0.id == selected } ?? 0))
        gtk_widget_set_tooltip_text(dropdown, tr("Cuenta para consultar el vehículo y usar sus mandos"))
        gtk_widget_set_valign(dropdown, GTK_ALIGN_CENTER)
        on(dropdown, "notify::selected") { [weak self] _ in
            let index = Int(gtk_drop_down_get_selected(cast(dropdown)))
            guard let self, options.indices.contains(index), options[index].id != selected else { return }
            self.store.selectAccount(options[index].id, for: vehicle)
        }
        return dropdown
    }

    /// Loads consumption, status, controls and the top view for the selected vehicle,
    /// restarting when the vehicle or the connection changes, like the .task modifiers on macOS.
    private func startVehicleTasks() {
        let key = store.vehicle.map { store.session.uuidString + $0.id }
        guard key != vehicleTasks?.key else { return }
        vehicleTasks?.tasks.forEach { $0.cancel() }
        vehicleTasks = nil
        bandKey = ""
        guard let key, let id = store.vehicle?.id else { return }
        let garage = store
        vehicleTasks = (key, [
            Task { await garage.loadConsumption(id) },
            Task { await garage.monitorStatus(id) },
            Task { await garage.controls.load(id) },
            Task { await garage.loadImage(.topView, for: id) },
        ])
        overview.vehicleChanged()
        controls.vehicleChanged()
        telemetry.vehicleChanged()
    }

    private func renderEmptyState() {
        UI.clear(empty)
        let page = adw_status_page_new()!
        gtk_widget_set_vexpand(page, 1)
        let content = UI.vbox(spacing: 16)
        gtk_widget_set_halign(content, GTK_ALIGN_CENTER)
        if store.source == .empty {
            UI.append(content, Assets.icon(ImageResource.mercedesStar, size: 72, ["merche-star"]))
            if let phase = access.phase {
                let spinner = gtk_spinner_new()!
                gtk_spinner_start(cast(spinner))
                UI.append(content, spinner, UI.label(phase, ["dim-label"], wrap: false))
                UI.append(content, UI.button(tr("Cancelar"), ["pill"]) { [weak self] in self?.access.cancel() })
            } else if access.canRestore {
                UI.append(content, UI.button(tr("Reintentar conexión"), ["pill", "suggested-action"]) { [weak self] in
                    self?.reconnect()
                })
            } else {
                UI.append(content, UI.button(tr("Entrar con Mercedes me"), ["pill", "suggested-action"]) { [weak self] in self?.signIn() })
            }
        } else if !store.garage.vehicles.isEmpty {
            adw_status_page_set_title(cast(page), tr("Selecciona un vehículo"))
        } else {
            adw_status_page_set_title(cast(page), store.source == .service ? tr("Sin vehículos disponibles") : tr("El archivo no contiene vehículos"))
            if store.source == .service {
                UI.append(content, UI.button(tr("Gestionar cuentas…"), ["pill"]) { [weak self] in self?.showSettings(tab: "accounts") })
            }
        }
        adw_status_page_set_child(cast(page), content)
        UI.append(empty, page)
    }
}

private final class FileCallback {
    let action: @MainActor (String) -> Void
    init(_ action: @escaping @MainActor (String) -> Void) { self.action = action }
}
#endif
