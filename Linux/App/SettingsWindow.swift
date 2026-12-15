#if os(Linux)
import CAdwaita
import Foundation

/// Settings, like Merche/SettingsView.swift: General (language, theme and accent
/// colour), Accounts (with account details) and Advanced (debug mode and request
/// identifiers). The same UserDefaults keys and raw values as macOS are used.
@MainActor
enum SettingsWindow {
    private static var current: SettingsDialog?

    /// Opens the settings window on `tab`: "general", "accounts" or "advanced".
    static func present(main: MainWindow, tab: String) {
        if let current {
            current.show(tab: tab)
            return
        }
        let dialog = SettingsDialog(main: main)
        current = dialog
        dialog.present(tab: tab) { current = nil }
    }

    /// Applies the saved theme and accent at startup.
    static func applyAppearance(_ defaults: UserDefaults) {
        SettingsTheme(rawValue: defaults.string(forKey: "tema") ?? "")?.apply()
        SettingsAccent(rawValue: defaults.string(forKey: "acento") ?? "")?.apply()
    }
}

/// The macOS Theme enum in SettingsView.swift, with the same raw values.
enum SettingsTheme: String, CaseIterable {
    case system = "Sistema", light = "Claro", dark = "Oscuro"

    @MainActor func apply() {
        let scheme: AdwColorScheme = switch self {
        case .system: ADW_COLOR_SCHEME_DEFAULT
        case .light: ADW_COLOR_SCHEME_FORCE_LIGHT
        case .dark: ADW_COLOR_SCHEME_FORCE_DARK
        }
        adw_style_manager_set_color_scheme(adw_style_manager_get_default(), scheme)
    }
}

/// The macOS Accent enum in SettingsView.swift, with the same raw values.
/// GNOME's accent palette stands in for the macOS system colours.
enum SettingsAccent: String, CaseIterable {
    case system = "Sistema", blue = "Azul", indigo = "Índigo", purple = "Violeta", pink = "Rosa"
    case orange = "Naranja", green = "Verde", turquoise = "Turquesa", graphite = "Grafito"

    var hex: String? {
        switch self {
        case .system: nil
        case .blue: "#3584e4"
        case .indigo: "#5a5fd6"
        case .purple: "#9141ac"
        case .pink: "#d56199"
        case .orange: "#ed5b00"
        case .green: "#3a944a"
        case .turquoise: "#2190a4"
        case .graphite: "#6f8396"
        }
    }

    private static var provider: UnsafeMutablePointer<GtkCssProvider>?

    /// Overrides libadwaita's accent colour, or restores the system one.
    @MainActor func apply() {
        guard let display = gdk_display_get_default() else { return }
        if let provider = Self.provider {
            gtk_style_context_remove_provider_for_display(display, cast(provider))
            g_object_unref(provider)
            Self.provider = nil
        }
        guard let hex else { return }
        // libadwaita 1.6 and later use CSS variables and derive the text accent colour
        // from the background one. Earlier versions use named colours.
        let css = adw_get_minor_version() >= 6 || adw_get_major_version() > 1
            ? ":root { --accent-bg-color: \(hex); }"
            : "@define-color accent_bg_color \(hex); @define-color accent_color \(hex); @define-color accent_fg_color white;"
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(provider, css)
        gtk_style_context_add_provider_for_display(display, cast(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 1)
        Self.provider = provider
    }
}

/// The settings window and its three pages.
@MainActor
private final class SettingsDialog {
    private unowned let main: MainWindow
    private let dialog: Widget
    private var pages: [String: Widget] = [:]
    private var accountGroups: [Widget] = []
    private var observers: [ObservationToken] = []
    private var renderPending = false
    // Advanced: the identifiers being edited and the saved ones.
    private lazy var app = AppIdentifiers.read(from: defaults)
    private lazy var stored = AppIdentifiers.read(from: defaults)
    private var advancedFooter: Widget?
    private var advancedButtons: (restore: Widget, discard: Widget, save: Widget)?
    private var entries: [(WritableKeyPath<AppIdentifiers, String>, Widget)] = []

    private var store: GarageStore { main.store }
    private var access: MercedesSignIn { main.access }
    private var defaults: UserDefaults { main.store.defaults }

    init(main: MainWindow) {
        self.main = main
        dialog = cast(adw_preferences_dialog_new())!
        adw_dialog_set_content_width(cast(dialog), 590)
        adw_dialog_set_content_height(cast(dialog), 520)
    }

    func present(tab: String, closed: @escaping @MainActor () -> Void) {
        buildPages()
        show(tab: tab)
        observers = [store.objectWillChange.observe { [weak self] in MainActor.assumeIsolated { self?.scheduleAccounts() } },
                     access.objectWillChange.observe { [weak self] in MainActor.assumeIsolated { self?.scheduleAccounts() } }]
        on(dialog, "closed") { [weak self] in
            self?.observers = []
            self?.store.savePreferences()
            closed()
        }
        adw_dialog_present(cast(dialog), main.window)
    }

    func show(tab: String) {
        let name = ["general", "accounts", "advanced"].contains(tab) ? tab : "general"
        adw_preferences_dialog_set_visible_page_name(cast(dialog), name)
    }

    /// Builds every page, also after a language change so the window follows the new language.
    private func buildPages() {
        for page in pages.values { adw_preferences_dialog_remove(cast(dialog), cast(page)) }
        accountGroups = []
        accountsKey = ""
        pages = [
            "general": page("general", tr("General"), "emblem-system-symbolic"),
            "accounts": page("accounts", tr("Cuentas"), "system-users-symbolic"),
            "advanced": page("advanced", tr("Avanzado"), "preferences-other-symbolic"),
        ]
        for name in ["general", "accounts", "advanced"] { adw_preferences_dialog_add(cast(dialog), cast(pages[name])) }
        buildGeneral()
        buildAccounts()
        buildAdvanced()
    }

    private func page(_ name: String, _ title: String, _ icon: String) -> Widget {
        let page = adw_preferences_page_new()!
        adw_preferences_page_set_name(cast(page), name)
        adw_preferences_page_set_title(cast(page), title)
        adw_preferences_page_set_icon_name(cast(page), icon)
        return page
    }

    private func group(_ title: String? = nil, description: String? = nil, in page: String) -> Widget {
        let group = adw_preferences_group_new()!
        if let title { adw_preferences_group_set_title(cast(group), title.markupEscaped) }
        if let description { adw_preferences_group_set_description(cast(group), description.markupEscaped) }
        adw_preferences_page_add(cast(pages[page]), cast(group))
        return group
    }

    // MARK: - General

    private func buildGeneral() {
        let language = group(in: "general")
        let preferences = LanguagePreferences.shared
        let options: [Language?] = [nil] + Language.allCases
        let names = options.map { option -> String in
            guard let option else { return tr("Automático (%@)", preferences.system.name) }
            return [Self.flag(option), option.name].compactMap { $0 }.joined(separator: "  ")
        }
        let picker = Self.comboRow(tr("Idioma"), names, selected: options.firstIndex { $0 == preferences.selection } ?? 0) { [weak self] index in
            guard let self, options.indices.contains(index), options[index] != LanguagePreferences.shared.selection else { return }
            LanguagePreferences.shared.selection = options[index]
            self.main.scheduleRender(force: true)
            // Rebuild once the dropdown has finished handling the selection.
            onIdle { [weak self] in
                self?.buildPages()
                self?.show(tab: "general")
            }
        }
        adw_preferences_group_add(cast(language), picker)

        let appearance = group(tr("Apariencia"), in: "general")
        let theme = SettingsTheme(rawValue: defaults.string(forKey: "tema") ?? "") ?? .system
        adw_preferences_group_add(cast(appearance), Self.comboRow(tr("Tema"), SettingsTheme.allCases.map { tr($0.rawValue) },
                                                                  selected: SettingsTheme.allCases.firstIndex(of: theme) ?? 0) { [weak self] index in
            let choice = SettingsTheme.allCases[index]
            self?.defaults.set(choice.rawValue, forKey: "tema")
            choice.apply()
            self?.main.scheduleRender(force: true)
        })

        let accentRow = adw_action_row_new()!
        adw_preferences_row_set_title(cast(accentRow), tr("Color de acento"))
        let swatches = UI.hbox(spacing: 8)
        gtk_widget_set_valign(swatches, GTK_ALIGN_CENTER)
        let accent = SettingsAccent(rawValue: defaults.string(forKey: "acento") ?? "") ?? .system
        var group: Widget?
        for option in SettingsAccent.allCases {
            let button = gtk_toggle_button_new()!
            if let group { gtk_toggle_button_set_group(cast(button), cast(group)) }
            group = group ?? button
            UI.style(button, ["merche-swatch", "merche-swatch-" + Self.swatchName(option)])
            gtk_widget_set_tooltip_text(button, tr(option.rawValue))
            gtk_toggle_button_set_active(cast(button), option == accent ? 1 : 0)
            on(button, "toggled") { [weak self] in
                guard gtk_toggle_button_get_active(cast(button)) != 0 else { return }
                self?.defaults.set(option.rawValue, forKey: "acento")
                option.apply()
            }
            UI.append(swatches, button)
        }
        adw_action_row_add_suffix(cast(accentRow), swatches)
        adw_preferences_group_add(cast(appearance), accentRow)
        Self.loadSwatchStyles()
    }

    private static func flag(_ language: Language) -> String? {
        switch language {
        case .es: "🇪🇸"
        case .en: "🇬🇧"
        case .fr: "🇫🇷"
        case .pt: "🇵🇹"
        case .ca: nil
        case .de: "🇩🇪"
        }
    }

    private static func swatchName(_ accent: SettingsAccent) -> String { String(describing: accent) }

    private static var swatchStylesLoaded = false

    private static func loadSwatchStyles() {
        guard !swatchStylesLoaded else { return }
        swatchStylesLoaded = true
        var css = """
            .merche-swatch { min-width: 21px; min-height: 21px; padding: 0; border-radius: 50%;
                             -gtk-icon-size: 12px; box-shadow: none; }
            .merche-swatch:checked { outline: 2px solid alpha(currentColor, 0.55); outline-offset: 2px; }
            .merche-swatch-system { background: conic-gradient(#e62d42, #ed5b00, #c88800, #3a944a, #3584e4, #9141ac, #e62d42); }
            """
        for accent in SettingsAccent.allCases {
            guard let hex = accent.hex else { continue }
            css += "\n.merche-swatch-\(swatchName(accent)) { background: \(hex); }"
        }
        UI.loadStyles(css)
    }

    /// An AdwComboRow listing `names`.
    private static func comboRow(_ title: String, _ names: [String], selected: Int,
                                 changed: @escaping @MainActor (Int) -> Void) -> Widget {
        var strings = names.map { UnsafePointer(strdup($0)) } + [nil]
        let model = gtk_string_list_new(&strings)
        strings.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
        let row = adw_combo_row_new()!
        adw_preferences_row_set_title(cast(row), title)
        adw_combo_row_set_model(cast(row), cast(model))
        g_object_unref(model)
        adw_combo_row_set_selected(cast(row), guint(max(0, selected)))
        on(row, "notify::selected") { _ in changed(Int(adw_combo_row_get_selected(cast(row)))) }
        return row
    }

    // MARK: - Accounts

    private func scheduleAccounts() {
        guard !renderPending else { return }
        renderPending = true
        onIdle { [weak self] in
            self?.renderPending = false
            self?.buildAccounts()
        }
    }

    private var accountsKey = ""

    /// Like AccountSettings on macOS: the accounts with their state and actions.
    /// Store updates that don't change what this page shows leave it alone, so a
    /// button keeps its focus while telemetry arrives.
    private func buildAccounts() {
        guard let page = pages["accounts"] else { return }
        let source: String = switch store.source {
        case .empty: "empty"
        case .service: "service"
        case .file(let name): "file:" + name
        }
        let key = ([access.phase ?? "", source, String(store.garage.vehicles.count)] + store.accounts.map { account in
            [account.id, account.name, account.failure ?? "", account.channelError ?? "", String(account.isConnecting),
             String(account.isConnected), account.vehicles.map { $0.licensePlate ?? $0.name }.joined(separator: ",")].joined(separator: "|")
        }).joined(separator: "\n")
        guard key != accountsKey || accountGroups.isEmpty else { return }
        accountsKey = key
        for group in accountGroups { adw_preferences_page_remove(cast(page), cast(group)) }
        accountGroups = []

        let accounts = group("Mercedes me", in: "accounts")
        accountGroups.append(accounts)
        let header = UI.hbox(spacing: 8)
        if let phase = access.phase {
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(cast(spinner))
            UI.append(header, spinner, UI.label(phase, ["dim-label"], wrap: false))
            UI.append(header, UI.button(tr("Cancelar")) { [weak self] in self?.access.cancel() })
        } else if case .file = store.source {
            UI.append(header, UI.button(tr("Cerrar archivo")) { [weak self] in self?.main.closeFile() })
        } else {
            let add = gtk_button_new()!
            let content = adw_button_content_new()!
            adw_button_content_set_icon_name(cast(content), "list-add-symbolic")
            adw_button_content_set_label(cast(content), tr("Añadir cuenta"))
            gtk_button_set_child(cast(add), content)
            on(add, "clicked") { [weak self] in self?.main.signIn() }
            UI.append(header, add)
        }
        adw_preferences_group_set_header_suffix(cast(accounts), header)

        if case .file(let name) = store.source {
            adw_preferences_group_add(cast(accounts), placeholder(tr("Instantánea abierta"), tr("Cierra «%@» para volver a tus cuentas.", name)))
        } else if store.accounts.isEmpty {
            adw_preferences_group_add(cast(accounts), placeholder(tr("Sin cuentas"), nil))
        } else {
            for account in store.accounts { adw_preferences_group_add(cast(accounts), row(account)) }
            if store.garage.vehicles.contains(where: { store.accounts(for: $0.id).count > 1 }) {
                adw_preferences_group_set_description(cast(accounts),
                    tr("En los vehículos compartidos, elige la cuenta junto a la matrícula.").markupEscaped)
            }
        }

        let display = group(in: "accounts")
        accountGroups.append(display)
        let toggle = adw_switch_row_new()!
        adw_preferences_row_set_title(cast(toggle), tr("Mostrar el nombre de la cuenta bajo cada matrícula"))
        adw_switch_row_set_active(cast(toggle), (defaults.object(forKey: "mostrarCuenta") as? Bool ?? true) ? 1 : 0)
        on(toggle, "notify::active") { [weak self] _ in
            self?.defaults.set(adw_switch_row_get_active(cast(toggle)) != 0, forKey: "mostrarCuenta")
            self?.main.scheduleRender(force: true)
        }
        adw_preferences_group_add(cast(display), toggle)
    }

    private func placeholder(_ title: String, _ description: String?) -> Widget {
        let box = UI.vbox(spacing: 6)
        UI.margins(box, 24)
        let heading = UI.label(title, ["title-4"], wrap: true)
        gtk_label_set_xalign(cast(heading), 0.5)
        UI.append(box, heading)
        if let description {
            let text = UI.label(description, ["dim-label"])
            gtk_label_set_xalign(cast(text), 0.5)
            gtk_label_set_justify(cast(text), GTK_JUSTIFY_CENTER)
            UI.append(box, text)
        }
        let row = gtk_list_box_row_new()!
        gtk_list_box_row_set_activatable(cast(row), 0)
        gtk_list_box_row_set_child(cast(row), box)
        return row
    }

    private func row(_ account: GarageStore.Account) -> Widget {
        let row = adw_action_row_new()!
        adw_preferences_row_set_title(cast(row), account.name.markupEscaped)
        adw_action_row_set_subtitle_lines(cast(row), 0)
        var lines: [String] = []
        if account.isConnecting {
            lines.append(tr("Conectando…").markupEscaped)
        } else if let failure = account.failure {
            lines.append("<span foreground=\"#e66100\">⚠ \(failure.markupEscaped)</span>")
        } else if account.isConnected {
            let count = account.vehicles.count
            lines.append((count == 1 ? tr("Conectada · 1 vehículo") : tr("Conectada · %@ vehículos", count)).markupEscaped)
        }
        if !account.vehicles.isEmpty {
            lines.append(account.vehicles.map { $0.licensePlate ?? $0.name }.joined(separator: " · ").markupEscaped)
        }
        if let status = account.channelError { lines.append(status.markupEscaped) }
        adw_action_row_set_subtitle(cast(row), lines.joined(separator: "\n"))

        let avatar = adw_avatar_new(32, account.name, 1)!
        adw_action_row_add_prefix(cast(row), avatar)

        let id = account.id, name = account.name
        let rename = UI.iconButton("document-edit-symbolic", tooltip: tr("Cambiar nombre")) { [weak self] in self?.rename(id, current: name) }
        let details = UI.iconButton("help-about-symbolic", tooltip: tr("Información de %@", name)) { [weak self] in
            guard let self else { return }
            AccountDetailsDialog.present(main: self.main, account: id)
        }
        var suffixes = [rename, details]
        if !account.isConnecting && (account.failure != nil || account.channelError != nil) {
            suffixes.append(UI.button(tr("Reintentar")) { [weak self] in self?.main.reconnect(id) })
        }
        suffixes.append(UI.button(tr("Cerrar sesión…")) { [weak self] in self?.main.confirmSignOut(id, name: name) })
        for (index, suffix) in suffixes.enumerated() {
            if index < 2 { UI.style(suffix, ["flat"]) }
            gtk_widget_set_valign(suffix, GTK_ALIGN_CENTER)
            adw_action_row_add_suffix(cast(row), suffix)
        }
        return row
    }

    /// Like the macOS rename alert: a name field whose Save button needs a free name.
    private func rename(_ id: String, current: String) {
        let alert = adw_alert_dialog_new(tr("Nombre de la cuenta en este equipo"),
                                         store.accounts.count > 1 ? tr("Elige un nombre distinto para cada cuenta.") : nil)!
        let entry = gtk_entry_new()!
        gtk_editable_set_text(cast(entry), current)
        gtk_entry_set_placeholder_text(cast(entry), tr("Nombre"))
        gtk_entry_set_activates_default(cast(entry), 1)
        adw_alert_dialog_set_extra_child(cast(alert), entry)
        adw_alert_dialog_add_response(cast(alert), "cancel", tr("Cancelar"))
        adw_alert_dialog_add_response(cast(alert), "save", tr("Guardar"))
        adw_alert_dialog_set_response_appearance(cast(alert), "save", ADW_RESPONSE_SUGGESTED)
        adw_alert_dialog_set_default_response(cast(alert), "save")
        adw_alert_dialog_set_close_response(cast(alert), "cancel")
        let store = store
        func text() -> String { String(cString: gtk_editable_get_text(cast(entry))) }
        func validate() { adw_alert_dialog_set_response_enabled(cast(alert), "save", store.isNameAvailable(text(), for: id) ? 1 : 0) }
        validate()
        on(entry, "changed") { validate() }
        on(alert, "response") { response in
            guard let response, String(cString: response.assumingMemoryBound(to: CChar.self)) == "save",
                  store.isNameAvailable(text(), for: id) else { return }
            store.renameAccount(id, name: text())
        }
        adw_dialog_present(cast(alert), dialog)
    }

    // MARK: - Advanced

    /// Like AdvancedSettings on macOS: debug mode and the request identifiers.
    private func buildAdvanced() {
        let debug = group(in: "advanced")
        let forced = ProcessInfo.processInfo.environment["MERCHE_DEBUG"] != nil
        let toggle = adw_switch_row_new()!
        adw_preferences_row_set_title(cast(toggle), tr("Modo de depuración"))
        adw_action_row_set_subtitle(cast(toggle), (forced ? tr("Para cambiar este ajuste, abre la app sin la variable MYMERCEDES_DEBUG.")
                                                          : tr("Permite ver el detalle de las lecturas y copiar llamadas de red con credenciales.")).markupEscaped)
        adw_switch_row_set_active(cast(toggle), forced || defaults.bool(forKey: "modoDepuracion") ? 1 : 0)
        gtk_widget_set_sensitive(toggle, forced ? 0 : 1)
        on(toggle, "notify::active") { [weak self] _ in
            guard !forced else { return }
            self?.defaults.set(adw_switch_row_get_active(cast(toggle)) != 0, forKey: "modoDepuracion")
            self?.main.scheduleRender(force: true)
        }
        adw_preferences_group_add(cast(debug), toggle)

        let identifiers = group(tr("Identificadores de las solicitudes"), in: "advanced")
        entries = []
        let fields: [(String, String, WritableKeyPath<AppIdentifiers, String>)] = [
            (tr("Aplicación"), "X-ApplicationName", \.name),
            (tr("Versión de la aplicación"), "ris-application-version", \.version),
            (tr("Sistema operativo"), "ris-os-name", \.system),
            (tr("Versión del sistema"), "ris-os-version", \.systemVersion),
            (tr("Versión del SDK"), "ris-sdk-version", \.sdk),
            ("User-Agent", tr("Deja User-Agent vacío para generarlo automáticamente."), \.customUserAgent),
        ]
        for (title, help, path) in fields {
            let row = adw_action_row_new()!
            adw_preferences_row_set_title(cast(row), title.markupEscaped)
            gtk_widget_set_tooltip_text(row, help)
            let entry = gtk_entry_new()!
            gtk_widget_set_valign(entry, GTK_ALIGN_CENTER)
            gtk_widget_set_size_request(entry, path == \.customUserAgent ? 300 : 220, -1)
            gtk_editable_set_text(cast(entry), app[keyPath: path])
            on(entry, "changed") { [weak self] in
                guard let self else { return }
                self.app[keyPath: path] = String(cString: gtk_editable_get_text(cast(entry)))
                self.updateAdvanced()
            }
            adw_action_row_add_suffix(cast(row), entry)
            adw_preferences_group_add(cast(identifiers), row)
            entries.append((path, entry))
        }

        let footer = UI.label("", ["caption"])
        gtk_widget_set_margin_top(footer, 8)
        adw_preferences_group_add(cast(identifiers), footer)
        advancedFooter = footer

        let buttons = UI.hbox(spacing: 8)
        gtk_widget_set_margin_top(buttons, 12)
        let restore = UI.button(tr("Restablecer valores")) { [weak self] in
            self?.app = AppIdentifiers()
            self?.fillEntries()
        }
        let spacer = UI.hbox()
        gtk_widget_set_hexpand(spacer, 1)
        let discard = UI.button(tr("Descartar")) { [weak self] in
            guard let self else { return }
            self.app = self.stored
            self.fillEntries()
        }
        let save = UI.button(tr("Guardar"), ["suggested-action"]) { [weak self] in
            guard let self, self.app.isValid else { return }
            self.app.save(in: self.defaults)
            self.stored = self.app
            self.updateAdvanced()
        }
        UI.append(buttons, restore, spacer, discard, save)
        let actions = group(in: "advanced")
        adw_preferences_group_add(cast(actions), buttons)
        advancedButtons = (restore, discard, save)
        updateAdvanced()
    }

    private func fillEntries() {
        for (path, entry) in entries where String(cString: gtk_editable_get_text(cast(entry))) != app[keyPath: path] {
            gtk_editable_set_text(cast(entry), app[keyPath: path])
        }
        updateAdvanced()
    }

    /// Updates the footer text and the button states, like the macOS form footer and toolbar.
    private func updateAdvanced() {
        if let (_, entry) = entries.first(where: { $0.0 == \AppIdentifiers.customUserAgent }) {
            gtk_entry_set_placeholder_text(cast(entry), app.defaultUserAgent)
        }
        if let footer = advancedFooter {
            var lines: [String] = []
            gtk_widget_remove_css_class(footer, "error")
            if !app.isValid {
                lines = [tr("Completa los campos con caracteres ASCII imprimibles, sin espacios en los extremos y con un máximo de 512 caracteres por cabecera.")]
                gtk_widget_add_css_class(footer, "error")
            } else if app != stored {
                lines = [tr("Los cambios se aplican a las próximas solicitudes de todas las cuentas.")]
                if store.accounts.contains(where: \.isConnected) { lines.append(tr("Pulsa Actualizar para reabrir los canales.")) }
            }
            gtk_label_set_text(cast(footer), lines.joined(separator: "\n"))
            gtk_widget_set_visible(footer, lines.isEmpty ? 0 : 1)
        }
        if let buttons = advancedButtons {
            gtk_widget_set_sensitive(buttons.restore, app == AppIdentifiers() ? 0 : 1)
            gtk_widget_set_sensitive(buttons.discard, app == stored ? 0 : 1)
            gtk_widget_set_sensitive(buttons.save, app.isValid && app != stored ? 1 : 0)
        }
    }
}

/// The network requests log shown in debug mode, like RequestHistory on macOS.
@MainActor
enum NetworkLog {
    static func present(main: MainWindow) {
        NetworkLogDialog(main: main).present()
    }
}
#endif
