#if os(Linux)
import CAdwaita
import Foundation

/// Starts the Linux app. Linux/Main/main.swift calls this.
///
/// Arguments: an optional snapshot JSON file to open, as with File → Import snapshot.
/// Set `MERCHE_SCREENSHOT=/path/file.png` to save the window as PNG after
/// `MERCHE_SCREENSHOT_DELAY` milliseconds (default 2000) and quit. For screenshots,
/// `MERCHE_VEHICLE` selects a vehicle by plate or VIN and `MERCHE_PAGE` a page
/// (`resumen`, `mandos` or `telemetria`). `MERCHE_OPEN` opens `settings`, `settings:<tab>`,
/// `history` or `network` after launch, and the screenshot then shows the newest window.
/// `MERCHE_WINDOW_SIZE=1140x1400` sets the window size for screenshots.
/// `MERCHE_DEMO=1` connects to a simulated Mercedes me service instead of a real account.
/// `MERCHE_SIGNIN_URL` opens the sign-in window at a test page and prints the callback URL it catches.
public enum LinuxApp {
    @MainActor public static func run(arguments: [String] = CommandLine.arguments) -> Int32 {
        // Before anything writes snapshots, history or cached tiles.
        do {
            try PrivateFiles.protect(data: URL.applicationSupportDirectory.appending(path: "Merche"),
                                     cache: URL.cachesDirectory.appending(path: "Merche"))
        } catch {
            FileHandle.standardError.write(Data("Merche: \(error.localizedDescription)\n".utf8))
        }
        MainQueue.attachToGLib()
        let app = adw_application_new("com.merche.Merche", GApplicationFlags(rawValue: 1 << 5))! // G_APPLICATION_NON_UNIQUE
        let file = arguments.dropFirst().first.map { URL(filePath: $0) }
        var main: MainWindow?

        on(app, "activate") {
            if let main { return gtk_window_present(cast(main.window)) }
            UI.loadStyles(styles)
            Assets.installIcons()
            let window = MainWindow(application: app)
            main = window
            addActions(app, window)
            let environment = ProcessInfo.processInfo.environment
            if let size = environment["MERCHE_WINDOW_SIZE"]?.split(separator: "x").compactMap({ Int32($0) }), size.count == 2 {
                gtk_window_set_default_size(cast(window.window), size[0], size[1])
            }
            if environment["MERCHE_DEMO"] != nil {
                gtk_window_present(cast(window.window))
                DemoService.start(main: window)
            } else {
                window.start(importing: file)
            }
            window.show(vehicle: environment["MERCHE_VEHICLE"], page: environment["MERCHE_PAGE"])
            if let target = environment["MERCHE_OPEN"] {
                let parts = target.split(separator: ":").map(String.init)
                switch parts.first {
                case "settings": window.showSettings(tab: parts.count > 1 ? parts[1] : "general")
                case "history": window.showTelemetryArchive()
                case "network": NetworkLog.present(main: window)
                default: break
                }
            }
            // Developer check: open the sign-in window at any page and print the callback it catches.
            if let page = environment["MERCHE_SIGNIN_URL"].flatMap(URL.init(string:)) {
                Task { @MainActor in
                    do { print("callback:", try await SignInWindow.present(page, parent: window.window).absoluteString) }
                    catch { print("sign-in failed:", error) }
                    g_application_quit(cast(app))
                }
            }
            if let path = environment["MERCHE_SCREENSHOT"] {
                let delay = environment["MERCHE_SCREENSHOT_DELAY"].flatMap(UInt32.init) ?? 2000
                saveScreenshot(to: path, after: delay, main: window.window) { g_application_quit(cast(app)) }
            }
        }
        on(app, "shutdown") { main?.shutdown() }
        // Quit normally on SIGTERM, SIGINT and SIGHUP, such as at logout, so shutdown saves preferences.
        for signal in [SIGTERM, SIGINT, SIGHUP] {
            g_unix_signal_add(signal, { app in
                g_application_quit(app?.assumingMemoryBound(to: GApplication.self))
                return 1 // G_SOURCE_CONTINUE
            }, UnsafeMutableRawPointer(app))
        }
        return g_application_run(cast(app), 0, nil)
    }

    private static let styles = """
        .merche-card { padding: 16px 18px; }
        .merche-value { font-size: 20pt; font-weight: 600; font-feature-settings: "tnum"; }
        .merche-vehicle-title { font-size: 27px; font-weight: 600; }
        .merche-plate { font-weight: 500; }
        .merche-top-row { min-height: 46px; }
        .merche-sidebar-footer { padding: 14px; }
        .merche-star { color: alpha(gray, 0.45); }
        .merche-overview { background-color: @view_bg_color; }
        .merche-measure-value { font-size: 20px; font-weight: 600; }
        .merche-consumption-value { font-size: 30px; font-weight: 500; }
        .merche-consumption-unit { font-size: 17px; }
        .merche-card-title { font-size: 15px; font-weight: 600; }
        .merche-status-card { border-radius: 15px; background-color: @card_bg_color; border: 1px solid alpha(currentColor, 0.09); }
        .merche-dark .merche-status-card { background-color: rgb(19, 26, 32); }
        .merche-status-tabs { border-bottom: 1px solid alpha(currentColor, 0.12); }
        .merche-tab { border-radius: 0; padding: 12px 6px; min-height: 23px; color: alpha(currentColor, 0.6); }
        .merche-tab-label { font-size: 13px; font-weight: 600; }
        .merche-tab-active { color: rgb(5, 105, 166); background-color: rgba(5, 105, 166, 0.065); box-shadow: inset 0 -2px rgb(5, 105, 166); }
        .merche-dark .merche-tab-active { color: rgb(105, 204, 255); background-color: rgba(105, 204, 255, 0.065); box-shadow: inset 0 -2px rgb(105, 204, 255); }
        .merche-blue { color: rgb(5, 105, 166); }
        .merche-dark .merche-blue { color: rgb(105, 204, 255); }
        .merche-warning-dot { color: rgb(255, 149, 0); font-size: 9px; }
        .merche-status-footer { background-color: rgba(5, 105, 166, 0.045); border-top: 1px solid alpha(currentColor, 0.12); }
        .merche-dark .merche-status-footer { background-color: rgba(105, 204, 255, 0.07); }
        .merche-tire-value { font-size: 25px; font-weight: 600; }
        .merche-unit { font-weight: 500; }
        .merche-reading { font-size: 12px; font-weight: 500; }
        .merche-reading-primary { font-size: 15px; font-weight: 600; }
        .merche-reading-medium { font-weight: 500; }
        .merche-warning-text { color: rgb(173, 82, 3); }
        .merche-dark .merche-warning-text { color: rgb(255, 149, 0); }
        .merche-caption2 { font-size: 11px; }
        .merche-segment { border-radius: 3px; background-color: alpha(currentColor, 0.25); min-height: 5px; }
        .merche-reading-button { padding: 3px; min-height: 0; font-weight: normal; }
        .merche-telemetry { background-color: @window_bg_color; }
        .merche-dark .merche-telemetry { background-color: rgb(11, 17, 21); }
        .merche-panel { padding: 16px; border-radius: 10px; background-color: @view_bg_color; border: 1px solid alpha(currentColor, 0.10); }
        .merche-dark .merche-panel { background-color: rgb(20, 28, 33); }
        .merche-panel-flush { padding: 0; }
        .merche-status-tile, .merche-signal-card { padding: 9px 10px; border-radius: 7px; background-color: @window_bg_color;
                                                   border: 1px solid alpha(currentColor, 0.08); }
        .merche-status-tile { border-radius: 6px; border: none; }
        .merche-dark .merche-status-tile, .merche-dark .merche-signal-card { background-color: rgb(11, 17, 21); }
        .merche-mint { color: rgb(0, 117, 87); }
        .merche-dark .merche-mint { color: rgb(102, 230, 191); }
        .merche-subheadline { font-size: 12px; }
        .merche-compare-value { font-size: 17px; font-weight: 600; }
        """

    @MainActor private static func addActions(_ app: UnsafeMutablePointer<AdwApplication>, _ window: MainWindow) {
        let actions: [(String, [String], @MainActor () -> Void)] = [
            ("import", ["<Control>o"], { window.chooseSnapshot() }),
            ("close-file", ["<Control>w"], { window.closeFile() }),
            ("history", [], { window.showTelemetryArchive() }),
            ("preferences", ["<Control>comma"], { window.showSettings() }),
            ("refresh", ["<Control>r"], { window.refresh() }),
            ("sign-in", [], { window.signIn() }),
            ("sign-out", [], { window.signOut() }),
            ("about", [], { window.showAbout() }),
            ("quit", ["<Control>q"], { g_application_quit(cast(app)) }),
        ]
        for (name, accelerators, perform) in actions {
            let action = g_simple_action_new(name, nil)!
            on(action, "activate") { _ in perform() }
            g_action_map_add_action(cast(app), cast(action))
            g_object_unref(action)
            guard !accelerators.isEmpty else { continue }
            var list = accelerators.map { UnsafePointer(strdup($0)) } + [nil]
            gtk_application_set_accels_for_action(cast(app), "app." + name, &list)
            list.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
        }
    }

    @MainActor private static func save(_ window: Widget, width: Double, height: Double, to path: String) -> Bool {
        guard let paintable = gtk_widget_paintable_new(window) else { return false }
        defer { g_object_unref(paintable) }
        guard let snapshot = gtk_snapshot_new() else { return false }
        gdk_paintable_snapshot(paintable, cast(snapshot), width, height)
        guard let node = gtk_snapshot_free_to_node(snapshot) else { return false }
        defer { gsk_render_node_unref(node) }
        guard let renderer = gtk_native_get_renderer(cast(window)),
              let texture = gsk_renderer_render_texture(renderer, node, nil) else { return false }
        defer { g_object_unref(texture) }
        return gdk_texture_save_to_png(texture, path) != 0
    }

    /// Saves the newest visible window, so dialogs and settings windows can be checked too.
    @MainActor private static func saveScreenshot(to path: String, after milliseconds: UInt32, main: Widget,
                                                  then done: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(milliseconds)))
            var window = main
            let toplevels = gtk_window_get_toplevels()
            for index in 0..<g_list_model_get_n_items(toplevels) {
                if let item = g_list_model_get_item(toplevels, index) {
                    let candidate: Widget = cast(item)!
                    if gtk_widget_get_visible(candidate) != 0, gtk_widget_get_width(candidate) > 0 { window = candidate }
                    g_object_unref(item)
                }
            }
            let width = Double(gtk_widget_get_width(window)), height = Double(gtk_widget_get_height(window))
            // A window that isn't on screen may get no new frames, so lay out its contents now.
            var child = gtk_widget_get_first_child(window)
            while let current = child {
                var area = GtkAllocation(x: 0, y: 0, width: Int32(width), height: Int32(height))
                gtk_widget_size_allocate(current, &area, -1)
                child = gtk_widget_get_next_sibling(current)
            }
            // The widget paintable can be empty until GTK has drawn a frame, so retry briefly.
            for _ in 0..<60 {
                if save(window, width: width, height: height, to: path) { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            done()
        }
    }
}
#endif
