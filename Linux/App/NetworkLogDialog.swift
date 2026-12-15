#if os(Linux)
import CAdwaita
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The network calls of an account, like RequestHistory in Merche/RequestLog.swift.
/// With several logs (the last sign-in attempt and each account), a dropdown chooses
/// one, as the macOS toolbar menu does.
@MainActor
final class NetworkLogDialog {
    private unowned let main: MainWindow
    private let dialog: Widget
    private let list = UI.vbox(spacing: 0)
    private var sources: [(name: String, log: RequestLog)] = []
    private var selected = 0
    private var observer: ObservationToken?
    private var renderPending = false

    init(main: MainWindow) {
        self.main = main
        dialog = cast(adw_dialog_new())!
        adw_dialog_set_title(cast(dialog), tr("Llamadas de red"))
        adw_dialog_set_content_width(cast(dialog), 660)
        adw_dialog_set_content_height(cast(dialog), 460)
    }

    func present() {
        let store = main.store
        if let access = store.accessLog { sources.append((tr("Último intento de acceso"), access)) }
        for account in store.accounts { sources.append((account.name, account.log)) }
        if sources.isEmpty { sources = [(tr("Llamadas de red"), store.log)] }
        // Like the macOS toolbar button, start with the first account when there is one.
        selected = store.accounts.isEmpty ? 0 : (store.accessLog == nil ? 0 : 1)

        let bar = adw_header_bar_new()!
        if sources.count > 1 {
            var names = sources.map { UnsafePointer(strdup($0.name)) } + [nil]
            let dropdown = gtk_drop_down_new_from_strings(&names)!
            names.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
            gtk_drop_down_set_selected(cast(dropdown), guint(selected))
            gtk_widget_set_tooltip_text(dropdown, tr("Llamadas de red por cuenta"))
            on(dropdown, "notify::selected") { [weak self] _ in
                guard let self else { return }
                self.selected = Int(gtk_drop_down_get_selected(cast(dropdown)))
                self.observe()
                self.render()
            }
            adw_header_bar_pack_start(cast(bar), dropdown)
        }
        let view = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(view), bar)
        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_widget_set_vexpand(scroll, 1)
        UI.margins(list, 12)
        gtk_scrolled_window_set_child(cast(scroll), list)
        adw_toolbar_view_set_content(cast(view), scroll)
        adw_dialog_set_child(cast(dialog), view)

        // The dialog keeps itself alive until it closes.
        let retained = Unmanaged.passRetained(self)
        on(dialog, "closed") { [weak self] in
            self?.observer = nil
            retained.release()
        }
        observe()
        render()
        adw_dialog_present(cast(dialog), main.window)
    }

    private func observe() {
        observer = sources[selected].log.objectWillChange.observe { [weak self] in
            MainActor.assumeIsolated { self?.scheduleRender() }
        }
    }

    private func scheduleRender() {
        guard !renderPending else { return }
        renderPending = true
        onIdle { [weak self] in
            self?.renderPending = false
            self?.render()
        }
    }

    private func render() {
        UI.clear(list)
        let calls = sources[selected].log.calls
        guard !calls.isEmpty else {
            let empty = adw_status_page_new()!
            adw_status_page_set_title(cast(empty), tr("Todavía no hay llamadas"))
            gtk_widget_set_vexpand(empty, 1)
            UI.append(list, empty)
            return
        }
        let box = gtk_list_box_new()!
        gtk_list_box_set_selection_mode(cast(box), GTK_SELECTION_NONE)
        UI.style(box, ["boxed-list"])
        for call in calls.reversed() { gtk_list_box_append(cast(box), row(call)) }
        UI.append(list, box)
    }

    private func row(_ call: ServiceCall) -> Widget {
        let line = UI.hbox(spacing: 12)
        UI.margins(line, 10)
        let text = UI.vbox(spacing: 4)
        gtk_widget_set_hexpand(text, 1)
        UI.append(text, UI.label(tr(call.operation.rawValue), ["heading"], selectable: true))
        let time = call.time.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: Language.current.locale))
        let summary = [time, call.httpCode.map { "HTTP \($0)" }, call.consumptionDetails == nil ? call.status.map(tr) : nil]
            .compactMap { $0 }.joined(separator: " · ")
        UI.append(text, UI.label(summary, [], selectable: true))
        if let detail = call.consumptionDetails { UI.append(text, UI.label(detail.text, [], selectable: true)) }
        UI.append(text, UI.label((call.request.httpMethod ?? "GET") + " " + call.displayPath, ["caption", "monospace"], selectable: true))

        let title = call.consumptionDetails == nil ? tr("Copiar curl con credenciales") : tr("Copiar diagnóstico")
        let copy = UI.button(title) {
            let value = call.consumptionDetails.map { tr("Consumo · HTTP 412\n") + $0.text } ?? call.curl
            gdk_clipboard_set_text(gdk_display_get_clipboard(gdk_display_get_default()), value)
        }
        gtk_widget_set_valign(copy, GTK_ALIGN_CENTER)
        UI.append(line, text, copy)

        let row = gtk_list_box_row_new()!
        gtk_list_box_row_set_activatable(cast(row), 0)
        gtk_list_box_row_set_child(cast(row), line)
        return row
    }
}
#endif
