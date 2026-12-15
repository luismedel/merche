#if os(Linux)
import CAdwaita
import Foundation

/// An account's details, like AccountDetails and AccountCard in Merche/AccountDetails.swift:
/// Profile, Vehicles, Access and Agreements, loaded through GarageStore.fetchDetails.
@MainActor
final class AccountDetailsDialog {
    private enum Category: String, CaseIterable {
        case profile = "Perfil", garage = "Vehículos", session = "Acceso", agreements = "Acuerdos"
    }

    private static var open: [String: AccountDetailsDialog] = [:]

    private unowned let main: MainWindow
    private let id: String
    private let dialog: Widget
    private let header = UI.hbox(spacing: 12)
    private let switcher = UI.hbox(spacing: 0, ["linked"])
    private let searchBar = UI.hbox(spacing: 10)
    private let search: Widget
    private let searchCount: Widget
    private let content = UI.vbox(spacing: 16)
    private var category = Category.profile
    private var data = AccountInfo()
    private var saved: Bool?
    private var telemetryHistory: [String: HistorySummary]?
    private var historyError = false
    private var isLoading = true
    private var showTaxDetails = false
    private var revision: UUID?
    private var wasConnecting = false
    private var tasks: [Task<Void, Never>] = []
    private var observers: [ObservationToken] = []
    private var renderPending = false

    private var store: GarageStore { main.store }
    private var account: GarageStore.Account? { store.accounts.first { $0.id == id } }

    static func present(main: MainWindow, account id: String) {
        if open[id] != nil { return }
        let details = AccountDetailsDialog(main: main, id: id)
        open[id] = details
        details.show()
    }

    private init(main: MainWindow, id: String) {
        self.main = main
        self.id = id
        dialog = cast(adw_dialog_new())!
        adw_dialog_set_content_width(cast(dialog), 446)
        adw_dialog_set_content_height(cast(dialog), 520)
        search = gtk_search_entry_new()!
        searchCount = UI.label("", ["dim-label", "numeric"], wrap: false)
    }

    private func show() {
        adw_dialog_set_title(cast(dialog), account?.name ?? "")
        let bar = adw_header_bar_new()!
        adw_header_bar_set_show_title(cast(bar), 0)
        let view = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(view), bar)

        let body = UI.vbox(spacing: 0)
        gtk_widget_set_margin_start(header, 18)
        gtk_widget_set_margin_end(header, 18)
        gtk_widget_set_margin_bottom(header, 14)
        gtk_widget_set_margin_start(switcher, 18)
        gtk_widget_set_margin_end(switcher, 18)
        gtk_widget_set_margin_bottom(switcher, 14)
        gtk_widget_set_halign(switcher, GTK_ALIGN_FILL)
        gtk_box_set_homogeneous(cast(switcher), 1)

        gtk_widget_set_hexpand(search, 1)
        gtk_search_entry_set_placeholder_text(cast(search), tr("Buscar acuerdos"))
        UI.append(searchBar, search, searchCount)
        gtk_widget_set_margin_start(searchBar, 18)
        gtk_widget_set_margin_end(searchBar, 18)
        gtk_widget_set_margin_top(searchBar, 14)
        on(search, "search-changed") { [weak self] in self?.render() }

        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(scroll, 1)
        UI.margins(content, 18)
        gtk_scrolled_window_set_child(cast(scroll), content)
        UI.append(body, header, switcher, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL), searchBar, scroll)
        adw_toolbar_view_set_content(cast(view), body)
        adw_dialog_set_child(cast(dialog), view)

        buildSwitcher()
        observers = [store.objectWillChange.observe { [weak self] in MainActor.assumeIsolated { self?.storeChanged() } }]
        on(dialog, "closed") { [weak self] in
            guard let self else { return }
            self.tasks.forEach { $0.cancel() }
            self.observers = []
            Self.open[self.id] = nil
        }
        revision = account?.revision
        wasConnecting = account?.isConnecting ?? false
        reload()
        adw_dialog_present(cast(dialog), main.window)
    }

    private var switcherCount: Int?

    /// Builds the category switcher, again only when the vehicle count in its label changes.
    private func buildSwitcher() {
        let count = account?.vehicles.count ?? 0
        guard count != switcherCount else { return }
        switcherCount = count
        UI.clear(switcher)
        var group: Widget?
        for option in Category.allCases {
            let title = option == .garage ? tr("Vehículos (%@)", account?.vehicles.count ?? 0) : tr(option.rawValue)
            let button = gtk_toggle_button_new_with_label(title)!
            if let group { gtk_toggle_button_set_group(cast(button), cast(group)) }
            group = group ?? button
            gtk_toggle_button_set_active(cast(button), option == category ? 1 : 0)
            on(button, "toggled") { [weak self] in
                guard let self, gtk_toggle_button_get_active(cast(button)) != 0, self.category != option else { return }
                self.category = option
                self.showTaxDetails = false
                self.render()
            }
            UI.append(switcher, button)
        }
    }

    // Like the macOS .task(id: query) and .onChange(of: account.isConnecting) handlers.
    private func storeChanged() {
        guard let account else { return }
        if account.revision != revision {
            revision = account.revision
            reload()
            return
        }
        if wasConnecting && !account.isConnecting { reload() }
        wasConnecting = account.isConnecting
        scheduleRender()
    }

    private func reload() {
        tasks.forEach { $0.cancel() }
        guard let account else { return }
        saved = main.access.saved(account.id)
        isLoading = true
        showTaxDetails = false
        data = AccountInfo()
        render()
        let store = store
        tasks = [
            Task { [weak self] in
                await store.fetchDetails(account) { part in
                    self?.data.receive(part)
                    self?.scheduleRender()
                }
                if !Task.isCancelled {
                    self?.isLoading = false
                    self?.render()
                }
            },
            Task { [weak self] in
                let keys = store.historyKeys(for: account)
                self?.historyError = false
                do {
                    let summary = try await store.telemetryHistory.summary(for: keys)
                    guard !Task.isCancelled else { return }
                    self?.telemetryHistory = summary
                } catch {
                    if !Task.isCancelled { self?.historyError = true }
                }
                self?.scheduleRender()
            },
        ]
    }

    private func scheduleRender() {
        guard !renderPending else { return }
        renderPending = true
        onIdle { [weak self] in
            self?.renderPending = false
            self?.render()
        }
    }

    // MARK: - Rendering

    private func render() {
        guard let account else { return }
        renderHeader(account)
        buildSwitcher()
        let showSearch = category == .agreements && !data.agreements.isEmpty
        gtk_widget_set_visible(searchBar, showSearch ? 1 : 0)
        UI.clear(content)
        switch category {
        case .profile: personalData(account)
        case .garage: garage(account)
        case .session: session(account)
        case .agreements: agreements()
        }
    }

    private func renderHeader(_ account: GarageStore.Account) {
        UI.clear(header)
        let profile = data.profile
        let avatar = adw_avatar_new(52, profile.name ?? account.name, profile.name == nil ? 0 : 1)!
        if let photo = data.photo {
            let bytes = photo.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
            var error: UnsafeMutablePointer<GError>?
            if let texture = gdk_texture_new_from_bytes(bytes, &error) {
                adw_avatar_set_custom_image(cast(avatar), cast(texture))
                g_object_unref(texture)
            }
            if let error { g_error_free(error) }
            g_bytes_unref(bytes)
        } else if profile.name == nil {
            adw_avatar_set_icon_name(cast(avatar), "avatar-default-symbolic")
        }

        let status: String
        if account.isConnecting { status = tr("Conectando…") }
        else if account.failure != nil { status = tr("Revisar conexión") }
        else { status = account.isConnected ? tr("Conectada") : tr("Sin conexión") }
        let text = UI.vbox(spacing: 4)
        gtk_widget_set_hexpand(text, 1)
        gtk_widget_set_valign(text, GTK_ALIGN_CENTER)
        UI.append(text, UI.label(profile.name ?? account.name, ["title-3"]))
        let line = UI.hbox(spacing: 6)
        let dot = UI.label("●", ["caption", account.failure != nil ? "warning" : account.isConnected ? "success" : "dim-label"], wrap: false)
        let caption = (profile.name == nil || profile.name == account.name) ? status : account.name + " · " + status
        let statusLabel = UI.label(caption, ["dim-label"], wrap: false, selectable: true)
        gtk_label_set_ellipsize(cast(statusLabel), PANGO_ELLIPSIZE_MIDDLE)
        UI.append(line, dot, statusLabel)
        UI.append(text, line)
        UI.append(header, avatar, text)

        if isLoading || account.isConnecting {
            let spinner = gtk_spinner_new()!
            gtk_spinner_start(cast(spinner))
            UI.append(header, spinner)
        } else {
            let refresh = UI.iconButton("view-refresh-symbolic", tooltip: tr("Volver a consultar la ficha")) { [weak self] in self?.reload() }
            UI.style(refresh, ["flat"])
            gtk_widget_set_valign(refresh, GTK_ALIGN_CENTER)
            UI.append(header, refresh)
        }
    }

    private func personalData(_ account: GarageStore.Account) {
        let profile = data.profile
        if let reason = data.failures[.profile] {
            warning(tr("Perfil de Mercedes me") + " · " + reason)
        } else if !isLoading, profile.contact.isEmpty, let session = data.session, session.subject == nil,
                  let permissions = session.permissions,
                  Set(permissions.split(separator: " ")).isDisjoint(with: ["profile", "email", "phone", "address"]) {
            emptyText(tr("Vuelve a iniciar sesión para solicitar acceso a tus datos de contacto."))
        } else if !isLoading, profile.name == nil, profile.contact.isEmpty {
            emptyText(tr("Sin datos de contacto para esta sesión."))
        }
        section(tr("Contacto"), rows: profile.contact)
        section(tr("Datos personales"), rows: profile.person)
        section(tr("Domicilio"), rows: profile.address)
        if let tax = profile.user["taxNumber"]?.trimmedText {
            let row = adw_action_row_new()!
            adw_preferences_row_set_title(cast(row), tr("Identificación fiscal").markupEscaped)
            if showTaxDetails { adw_action_row_add_suffix(cast(row), UI.label(tax, [], wrap: false, selectable: true)) }
            let toggle = UI.button(showTaxDetails ? tr("Ocultar") : tr("Mostrar")) { [weak self] in
                self?.showTaxDetails.toggle()
                self?.render()
            }
            gtk_widget_set_valign(toggle, GTK_ALIGN_CENTER)
            adw_action_row_add_suffix(cast(row), toggle)
            let list = boxedList()
            gtk_list_box_append(cast(list), row)
            UI.append(content, list)
        }
        section(tr("Preferencias de contacto"), rows: profile.communications)
        section(tr("Unidades y ajustes del conductor"), rows: profile.preferences)
        if let reason = data.failures[.photo] { warning(tr("Foto de perfil") + " · " + reason) }
    }

    private func garage(_ account: GarageStore.Account) {
        if let failure = account.failure { warning(tr("Garaje") + " · " + failure) }
        let vehicles = account.vehicles
        if vehicles.isEmpty {
            if !account.isConnecting && account.failure == nil { emptyText(tr("Sin vehículos disponibles")) }
            return
        }
        if historyError {
            warning(tr("Histórico local") + " · " + tr("No se pudo consultar la base de este equipo."))
        }
        for car in vehicles {
            let box = UI.vbox(spacing: 10)
            section(car.model.description, rows: AccountProfile.permissions(car), into: box)
            if !historyError, let telemetryHistory {
                if let summary = telemetryHistory[car.id] {
                    UI.append(box, statistics(summary))
                } else {
                    UI.append(box, UI.label(tr("Sin lecturas guardadas en este equipo."), ["dim-label"]))
                }
            }
            UI.append(content, box)
        }
    }

    private func statistics(_ summary: HistorySummary) -> Widget {
        let card = UI.vbox(spacing: 10, ["card", "merche-history-summary"])
        UI.margins(card, 0)
        let inner = UI.vbox(spacing: 10)
        UI.margins(inner, 12)
        let title = UI.label(tr("Histórico local · Todas las cuentas"), ["dim-label"])
        gtk_label_set_xalign(cast(title), 0.5)
        let digits = UI.hbox(spacing: 0)
        gtk_box_set_homogeneous(cast(digits), 1)
        let locale = Language.current.locale
        for (number, name) in [(summary.signals.formatted(.number.locale(locale)), tr("Señales distintas")),
                               (summary.readings.formatted(.number.locale(locale)), tr("Lecturas guardadas"))] {
            let digit = UI.vbox(spacing: 2)
            let value = UI.label(number, ["title-2", "numeric"], wrap: false)
            let caption = UI.label(name, ["dim-label"], wrap: false)
            gtk_label_set_xalign(cast(value), 0.5)
            gtk_label_set_xalign(cast(caption), 0.5)
            UI.append(digit, value, caption)
            UI.append(digits, digit)
        }
        UI.append(inner, title, digits)
        if let first = summary.first, let last = summary.last {
            UI.append(inner, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL))
            for detail in [AccountDetail(tr("Primera recepción"), AccountProfile.formattedDate(first)),
                           AccountDetail(tr("Última recepción"), AccountProfile.formattedDate(last))] {
                UI.append(inner, plainRow(detail))
            }
        }
        UI.append(card, inner)
        return card
    }

    private func session(_ account: GarageStore.Account) {
        var rows = [AccountDetail(tr("Sesión guardada"), saved.map { $0 ? tr("Sí") : tr("No") } ?? tr("Sin comprobar"))]
        if let session = data.session {
            rows.append(AccountDetail(tr("Renovación"), session.refreshable ? tr("Automática") : tr("No disponible")))
            if let expiresAt = session.expiresAt { rows.append(AccountDetail(tr("Acceso válido hasta"), AccountProfile.formattedDate(expiresAt))) }
            if let permissions = session.permissions, !permissions.isEmpty { rows.append(AccountDetail(tr("Permisos concedidos"), permissions)) }
        }
        if let channel = account.channelStatus { rows.append(AccountDetail(tr("Telemetría"), channel)) }
        section(tr("Sesión en este equipo"), rows: rows)
        section(tr("Identidad y verificación"), rows: data.profile.identification)
        if let reason = data.failures[.openID] { warning(tr("Identidad OpenID") + " · " + reason) }
    }

    private func agreements() {
        let filter = String(cString: gtk_editable_get_text(cast(search))).trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = data.agreements.filter { $0.matches(with: filter) }
        let total = data.agreements.count
        gtk_label_set_text(cast(searchCount), visible.count == total ? (total == 1 ? tr("1 acuerdo") : tr("%@ acuerdos", total))
                                                                       : tr("%@ de %@", visible.count, total))
        if let reason = data.failures[.agreements] { warning(reason) }
        if !data.agreements.isEmpty {
            if visible.isEmpty {
                emptyText(tr("Sin coincidencias"))
            } else {
                let list = boxedList()
                for agreement in visible {
                    let row = adw_action_row_new()!
                    adw_preferences_row_set_title(cast(row), agreement.title.markupEscaped)
                    adw_action_row_set_subtitle(cast(row), agreement.text.markupEscaped)
                    adw_action_row_set_title_lines(cast(row), 0)
                    adw_action_row_set_subtitle_lines(cast(row), 0)
                    if let link = agreement.link {
                        UI.style(row, ["merche-link-row"])
                        gtk_widget_set_tooltip_text(row, tr("Abrir en el navegador · ") + (link.host ?? ""))
                        adw_action_row_add_suffix(cast(row), gtk_image_new_from_icon_name("adw-external-link-symbolic"))
                        gtk_list_box_row_set_activatable(cast(row), 1)
                        on(row, "activated") { [weak self] in self?.openLink(link) }
                    } else {
                        adw_action_row_set_subtitle_selectable(cast(row), 1)
                    }
                    gtk_list_box_append(cast(list), row)
                }
                UI.append(content, list)
            }
        } else if !isLoading && data.failures[.agreements] == nil {
            emptyText(tr("Sin datos sobre los acuerdos."))
        }
    }

    private func openLink(_ url: URL) {
        let launcher = gtk_uri_launcher_new(url.absoluteString)!
        gtk_uri_launcher_launch(launcher, cast(main.window), nil, nil, nil)
        g_object_unref(launcher)
    }

    // MARK: - Pieces

    private func boxedList() -> Widget {
        let list = gtk_list_box_new()!
        gtk_list_box_set_selection_mode(cast(list), GTK_SELECTION_NONE)
        UI.style(list, ["boxed-list"])
        return list
    }

    private func section(_ title: String, rows: [AccountDetail], into box: Widget? = nil) {
        guard !rows.isEmpty else { return }
        let section = UI.vbox(spacing: 8)
        UI.append(section, UI.label(title, ["heading"], selectable: true))
        let list = boxedList()
        for detail in rows {
            let row = gtk_list_box_row_new()!
            gtk_list_box_row_set_activatable(cast(row), 0)
            let item = plainRow(detail)
            UI.margins(item, 10)
            gtk_list_box_row_set_child(cast(row), item)
            gtk_list_box_append(cast(list), row)
        }
        UI.append(section, list)
        UI.append(box ?? content, section)
    }

    /// A title on the left and its value on the right, like the macOS detail rows.
    private func plainRow(_ detail: AccountDetail) -> Widget {
        let row = UI.hbox(spacing: 12)
        let title = UI.label(detail.title, ["dim-label"])
        gtk_widget_set_size_request(title, 140, -1)
        gtk_widget_set_valign(title, GTK_ALIGN_START)
        let value = UI.label(detail.text, [], selectable: true)
        gtk_label_set_xalign(cast(value), 1)
        gtk_label_set_justify(cast(value), GTK_JUSTIFY_RIGHT)
        gtk_widget_set_hexpand(value, 1)
        UI.append(row, title, value)
        return row
    }

    private func warning(_ message: String) {
        let row = UI.hbox(spacing: 8)
        let icon = gtk_image_new_from_icon_name("dialog-warning-symbolic")!
        UI.style(icon, ["warning"])
        gtk_widget_set_valign(icon, GTK_ALIGN_START)
        UI.append(row, icon, UI.label(message, ["dim-label"], selectable: true))
        UI.append(content, row)
    }

    private func emptyText(_ text: String) {
        let label = UI.label(text, ["dim-label"])
        gtk_label_set_xalign(cast(label), 0.5)
        gtk_label_set_justify(cast(label), GTK_JUSTIFY_CENTER)
        gtk_widget_set_margin_top(label, 40)
        gtk_widget_set_margin_bottom(label, 40)
        UI.append(content, label)
    }
}
#endif
