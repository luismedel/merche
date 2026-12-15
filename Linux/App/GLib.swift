#if os(Linux)
import CAdwaita
import Foundation

// Small helpers for calling GTK 4 and libadwaita from Swift.

typealias Widget = UnsafeMutablePointer<GtkWidget>

/// GObject pointers convert freely between class types, like the C cast macros.
func cast<T>(_ pointer: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<T>? { pointer?.assumingMemoryBound(to: T.self) }
func cast<T, U>(_ pointer: UnsafeMutablePointer<U>?) -> UnsafeMutablePointer<T>? { cast(UnsafeMutableRawPointer(pointer)) }
func cast<U>(_ pointer: UnsafeMutablePointer<U>?) -> OpaquePointer? { pointer.map(OpaquePointer.init) }
func cast<T>(_ pointer: OpaquePointer?) -> UnsafeMutablePointer<T>? { pointer.map { UnsafeMutablePointer<T>($0) } }
func cast(_ pointer: OpaquePointer?) -> OpaquePointer? { pointer }
func cast(_ pointer: UnsafeMutableRawPointer?) -> OpaquePointer? { pointer.map(OpaquePointer.init) }

/// g_object_unref for the GTK types that Swift imports as opaque or typed pointers.
func g_object_unref(_ object: OpaquePointer?) { CAdwaita.g_object_unref(UnsafeMutableRawPointer(object)) }
func g_object_unref<T>(_ object: UnsafeMutablePointer<T>?) { CAdwaita.g_object_unref(UnsafeMutableRawPointer(object)) }

// MARK: - Swift concurrency on the GLib main loop

@_silgen_name("_dispatch_get_main_queue_handle_4CF") private func dispatchMainQueueHandle() -> Int32
@_silgen_name("_dispatch_main_queue_callback_4CF") private func dispatchMainQueueCallback(_ message: UnsafeMutableRawPointer?)

/// The main actor runs on libdispatch's main queue, which only `dispatch_main()`
/// or a run loop drains. GTK runs GLib's loop instead, so watch the main queue's
/// event descriptor from GLib and drain the queue when it fires.
enum MainQueue {
    static func attachToGLib() {
        let descriptor = dispatchMainQueueHandle()
        g_unix_fd_add(descriptor, G_IO_IN, { descriptor, _, _ in
            var counter: UInt64 = 0
            _ = read(descriptor, &counter, MemoryLayout<UInt64>.size)
            dispatchMainQueueCallback(nil)
            return 1 // G_SOURCE_CONTINUE
        }, nil)
    }
}

// MARK: - Signals

/// Holds a Swift closure for the lifetime of a signal connection.
private final class Handler<Function> {
    let function: Function
    init(_ function: Function) { self.function = function }
}

private let releaseHandler: GClosureNotify = { data, _ in
    guard let data else { return }
    Unmanaged<AnyObject>.fromOpaque(data).release()
}

private func connect<Function>(_ instance: UnsafeMutableRawPointer?, _ signal: String, _ function: Function,
                               thunk: GCallback) {
    let data = Unmanaged.passRetained(Handler(function) as AnyObject).toOpaque()
    g_signal_connect_data(instance, signal, thunk, data, releaseHandler, GConnectFlags(rawValue: 0))
}

private func handler<Function>(_ data: UnsafeMutableRawPointer?) -> Function {
    (Unmanaged<AnyObject>.fromOpaque(data!).takeUnretainedValue() as! Handler<Function>).function
}

/// Connects a signal whose handler takes no arguments besides the instance.
func on<T>(_ instance: UnsafeMutablePointer<T>?, _ signal: String, _ action: @escaping @MainActor () -> Void) {
    typealias Function = @MainActor () -> Void
    let thunk: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
        let action: Function = handler(data)
        MainActor.assumeIsolated { action() }
    }
    connect(UnsafeMutableRawPointer(instance), signal, action as Function, thunk: unsafeBitCast(thunk, to: GCallback.self))
}

func on(_ instance: OpaquePointer?, _ signal: String, _ action: @escaping @MainActor () -> Void) {
    on(UnsafeMutablePointer<GObject>(instance), signal, action)
}

func on(_ instance: OpaquePointer?, _ signal: String, _ action: @escaping @MainActor (UnsafeMutableRawPointer?) -> Void) {
    on(UnsafeMutablePointer<GObject>(instance), signal, action)
}

/// Connects a signal whose handler receives one pointer argument.
func on<T>(_ instance: UnsafeMutablePointer<T>?, _ signal: String,
           _ action: @escaping @MainActor (UnsafeMutableRawPointer?) -> Void) {
    typealias Function = @MainActor (UnsafeMutableRawPointer?) -> Void
    let thunk: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, argument, data in
        let action: Function = handler(data)
        MainActor.assumeIsolated { action(argument) }
    }
    connect(UnsafeMutableRawPointer(instance), signal, action as Function, thunk: unsafeBitCast(thunk, to: GCallback.self))
}

/// Connects a signal whose handler returns a boolean, such as `close-request`.
func onBool<T>(_ instance: UnsafeMutablePointer<T>?, _ signal: String, _ action: @escaping @MainActor () -> Bool) {
    typealias Function = @MainActor () -> Bool
    let thunk: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> gboolean = { _, data in
        let action: Function = handler(data)
        return MainActor.assumeIsolated { action() } ? 1 : 0
    }
    connect(UnsafeMutableRawPointer(instance), signal, action as Function, thunk: unsafeBitCast(thunk, to: GCallback.self))
}

/// Connects a signal whose handler receives two pointer arguments and returns a boolean.
func onBool2<T>(_ instance: UnsafeMutablePointer<T>?, _ signal: String,
                _ action: @escaping @MainActor (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Bool) {
    typealias Function = @MainActor (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Bool
    let thunk: @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?,
                               UnsafeMutableRawPointer?) -> gboolean = { _, first, second, data in
        let action: Function = handler(data)
        return MainActor.assumeIsolated { action(first, second) } ? 1 : 0
    }
    connect(UnsafeMutableRawPointer(instance), signal, action as Function, thunk: unsafeBitCast(thunk, to: GCallback.self))
}

/// Runs `action` once when the main loop is idle.
func onIdle(_ action: @escaping @MainActor () -> Void) {
    let data = Unmanaged.passRetained(Handler(action) as AnyObject).toOpaque()
    g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, { data in
        let action: @MainActor () -> Void = handler(data)
        MainActor.assumeIsolated { action() }
        return 0 // G_SOURCE_REMOVE
    }, data, { data in Unmanaged<AnyObject>.fromOpaque(data!).release() })
}

// MARK: - Widgets

extension String {
    /// Escapes text for Pango markup.
    var markupEscaped: String {
        guard let escaped = g_markup_escape_text(self, -1) else { return self }
        defer { g_free(escaped) }
        return String(cString: escaped)
    }
}

enum UI {
    static func label(_ text: String, _ classes: [String] = [], wrap: Bool = true, selectable: Bool = false) -> Widget {
        let label = gtk_label_new(text)!
        gtk_label_set_xalign(cast(label), 0)
        if wrap {
            gtk_label_set_wrap(cast(label), 1)
            gtk_label_set_wrap_mode(cast(label), PANGO_WRAP_WORD_CHAR)
        }
        if selectable { gtk_label_set_selectable(cast(label), 1) }
        style(label, classes)
        return label
    }

    static func box(_ orientation: GtkOrientation, spacing: Int32 = 0, _ classes: [String] = []) -> Widget {
        let box = gtk_box_new(orientation, spacing)!
        style(box, classes)
        return box
    }

    static func vbox(spacing: Int32 = 0, _ classes: [String] = []) -> Widget { box(GTK_ORIENTATION_VERTICAL, spacing: spacing, classes) }
    static func hbox(spacing: Int32 = 0, _ classes: [String] = []) -> Widget { box(GTK_ORIENTATION_HORIZONTAL, spacing: spacing, classes) }

    static func append(_ box: Widget, _ children: Widget?...) {
        for case let child? in children { gtk_box_append(cast(box), child) }
    }

    static func clear(_ box: Widget) {
        while let child = gtk_widget_get_first_child(box) { gtk_box_remove(cast(box), child) }
    }

    static func style(_ widget: Widget, _ classes: [String]) {
        for name in classes { gtk_widget_add_css_class(widget, name) }
    }

    static func button(_ title: String, _ classes: [String] = [], action: @escaping @MainActor () -> Void) -> Widget {
        let button = gtk_button_new_with_label(title)!
        style(button, classes)
        on(button, "clicked", action)
        return button
    }

    static func iconButton(_ icon: String, tooltip: String, action: @escaping @MainActor () -> Void) -> Widget {
        let button = gtk_button_new_from_icon_name(icon)!
        gtk_widget_set_tooltip_text(button, tooltip)
        on(button, "clicked", action)
        return button
    }

    /// Shows encoded image data, or nothing if it can't be decoded.
    static func picture(_ data: Data, height: Int32) -> Widget? {
        let bytes = data.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(bytes) }
        var error: UnsafeMutablePointer<GError>?
        guard let texture = gdk_texture_new_from_bytes(bytes, &error) else {
            if let error { g_error_free(error) }
            return nil
        }
        defer { g_object_unref(texture) }
        let picture = gtk_picture_new_for_paintable(cast(texture))!
        gtk_picture_set_content_fit(cast(picture), GTK_CONTENT_FIT_CONTAIN)
        gtk_widget_set_size_request(picture, -1, height)
        return picture
    }

    static func margins(_ widget: Widget, _ value: Int32) {
        gtk_widget_set_margin_top(widget, value)
        gtk_widget_set_margin_bottom(widget, value)
        gtk_widget_set_margin_start(widget, value)
        gtk_widget_set_margin_end(widget, value)
    }

    /// A scrolling page whose content stays readable on wide windows.
    static func page(_ content: Widget, maxWidth: Int32 = 1040, margin: Int32 = 22) -> Widget {
        let clamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(cast(clamp), maxWidth)
        adw_clamp_set_tightening_threshold(cast(clamp), maxWidth)
        margins(content, margin)
        adw_clamp_set_child(cast(clamp), content)
        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(cast(scroll), clamp)
        // Rebuilt content shouldn't make the page jump to whichever widget gets focus.
        if let viewport = gtk_scrolled_window_get_child(cast(scroll)) { gtk_viewport_set_scroll_to_focus(cast(viewport), 0) }
        gtk_widget_set_vexpand(scroll, 1)
        return scroll
    }

    /// A rounded panel like the macOS Card and panelSurface.
    static func card(spacing: Int32 = 6, _ classes: [String] = []) -> Widget {
        vbox(spacing: spacing, ["card", "merche-card"] + classes)
    }

    /// A list row with plain-text title and subtitle.
    static func row(_ title: String, _ subtitle: String?) -> Widget {
        let row = adw_action_row_new()!
        adw_preferences_row_set_use_markup(cast(row), 0)
        adw_preferences_row_set_title(cast(row), title)
        if let subtitle { adw_action_row_set_subtitle(cast(row), subtitle) }
        adw_action_row_set_subtitle_selectable(cast(row), 1)
        return row
    }

    /// A label with an icon in front, like a SwiftUI Label.
    static func iconLabel(_ icon: String, _ text: String, _ classes: [String] = []) -> Widget {
        let box = hbox(spacing: 6, classes)
        append(box, gtk_image_new_from_icon_name(icon), label(text, [], wrap: false))
        return box
    }

    /// A widget drawn with cairo. `draw` receives the cairo context, width and height.
    static func drawing(width: Int32, height: Int32, draw: @escaping @MainActor (OpaquePointer, Double, Double) -> Void) -> Widget {
        let area = gtk_drawing_area_new()!
        gtk_drawing_area_set_content_width(cast(area), width)
        gtk_drawing_area_set_content_height(cast(area), height)
        let data = Unmanaged.passRetained(DrawHandler(draw)).toOpaque()
        gtk_drawing_area_set_draw_func(cast(area), { _, cairo, width, height, data in
            let handler = Unmanaged<DrawHandler>.fromOpaque(data!).takeUnretainedValue()
            MainActor.assumeIsolated { handler.draw(cairo!, Double(width), Double(height)) }
        }, data, { data in Unmanaged<DrawHandler>.fromOpaque(data!).release() })
        return area
    }

    /// Paints `pixbuf` scaled into `rect`, with optional opacity.
    static func paint(_ pixbuf: OpaquePointer, in cairo: OpaquePointer, x: Double, y: Double, width: Double, height: Double,
                      alpha: Double = 1) {
        let w = Double(gdk_pixbuf_get_width(pixbuf)), h = Double(gdk_pixbuf_get_height(pixbuf))
        guard w > 0, h > 0, width > 0, height > 0 else { return }
        cairo_save(cairo)
        cairo_translate(cairo, x, y)
        cairo_scale(cairo, width / w, height / h)
        gdk_cairo_set_source_pixbuf(cairo, pixbuf, 0, 0)
        cairo_pattern_set_filter(cairo_get_source(cairo), CAIRO_FILTER_GOOD)
        if alpha < 1 { cairo_paint_with_alpha(cairo, alpha) } else { cairo_paint(cairo) }
        cairo_restore(cairo)
    }

    /// The widget's current text colour, for drawing that should follow the theme.
    static func foreground(_ widget: Widget) -> GdkRGBA {
        var color = GdkRGBA()
        gtk_widget_get_color(widget, &color)
        return color
    }

    static func loadStyles(_ css: String) {
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(provider, css)
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), cast(provider),
                                                   guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }
}
final class DrawHandler {
    let draw: @MainActor (OpaquePointer, Double, Double) -> Void
    init(_ draw: @escaping @MainActor (OpaquePointer, Double, Double) -> Void) { self.draw = draw }
}
#endif
