#if os(Linux)
import CAdwaita
import Foundation

/// The command animations, like CommandFrame and CommandSequence in Merche/CommandGraphics.swift.
/// Each sprite sheet holds 48 frames in rows of eight.
@MainActor
enum ControlsAnimation {
    private static var frames: [String: [OpaquePointer]] = [:]

    /// A widget that plays `animation` in a square of `side` points while it's on screen.
    static func widget(_ animation: CommandAnimation, side: Int32) -> Widget? {
        guard let textures = textures(animation.image), !textures.isEmpty else { return nil }
        let picture = gtk_picture_new_for_paintable(cast(textures[0]))!
        gtk_picture_set_content_fit(cast(picture), GTK_CONTENT_FIT_CONTAIN)
        gtk_widget_set_size_request(picture, side, side)
        gtk_widget_set_valign(picture, GTK_ALIGN_CENTER)
        let state = Unmanaged.passRetained(Playback(textures: textures, duration: animation.duration)).toOpaque()
        // The frame clock stops calling back when the widget is unmapped or destroyed.
        gtk_widget_add_tick_callback(picture, { widget, clock, data in
            let playback = Unmanaged<Playback>.fromOpaque(data!).takeUnretainedValue()
            let now = gdk_frame_clock_get_frame_time(clock)
            if playback.start == 0 { playback.start = now }
            let elapsed = Double(now - playback.start) / 1_000_000
            let index = Int(elapsed / (playback.duration / 48)) % playback.textures.count
            if index != playback.index {
                playback.index = index
                gtk_picture_set_paintable(OpaquePointer(widget), cast(playback.textures[index]))
            }
            return 1 // G_SOURCE_CONTINUE
        }, state, { data in Unmanaged<Playback>.fromOpaque(data!).release() })
        return picture
    }

    /// Whether the desktop allows animations, like accessibilityReduceMotion on macOS.
    static var animationsEnabled: Bool {
        guard let settings = gtk_settings_get_default() else { return true }
        var value = GValue()
        g_value_init(&value, gboolean_type())
        defer { g_value_unset(&value) }
        let object: UnsafeMutablePointer<GObject> = cast(settings)!
        g_object_get_property(object, "gtk-enable-animations", &value)
        return g_value_get_boolean(&value) != 0
    }

    private static func gboolean_type() -> GType { GType(5 << 2) } // G_TYPE_BOOLEAN

    /// The 48 frames of a sprite sheet as textures, cached by sheet and appearance.
    private static func textures(_ resource: ImageResource) -> [OpaquePointer]? {
        guard let file = Assets.file(resource) else { return nil }
        if let cached = frames[file.path] { return cached }
        var error: UnsafeMutablePointer<GError>?
        guard let sheet = gdk_pixbuf_new_from_file(file.path, &error) else {
            if let error { g_error_free(error) }
            return nil
        }
        defer { g_object_unref(sheet) }
        let width = Int(gdk_pixbuf_get_width(sheet)), height = Int(gdk_pixbuf_get_height(sheet))
        let side = width / 8
        guard side > 0, height >= side * 6, gdk_pixbuf_get_n_channels(sheet) == 4,
              gdk_pixbuf_get_bits_per_sample(sheet) == 8, let pixels = gdk_pixbuf_read_pixels(sheet) else { return nil }
        let stride = Int(gdk_pixbuf_get_rowstride(sheet))
        var result: [OpaquePointer] = []
        for index in 0..<48 {
            let x = (index % 8) * side, y = (index / 8) * side
            var frame = Data(capacity: side * side * 4)
            for row in 0..<side {
                frame.append(pixels + (y + row) * stride + x * 4, count: side * 4)
            }
            let bytes = frame.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
            defer { g_bytes_unref(bytes) }
            if let texture = gdk_memory_texture_new(Int32(side), Int32(side), GDK_MEMORY_R8G8B8A8, bytes, gsize(side * 4)) {
                result.append(texture)
            }
        }
        frames[file.path] = result
        return result
    }
}

private final class Playback {
    let textures: [OpaquePointer]
    let duration: Double
    var start = 0
    var index = 0
    init(textures: [OpaquePointer], duration: Double) {
        self.textures = textures
        self.duration = duration
    }
}
#endif
