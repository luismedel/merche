#if os(Linux)
import CAdwaita
import Foundation

/// The vehicle photo at the top of the Summary page, like Merche/VehicleHeader.swift:
/// showroom views that rotate when dragged, a cut-out photo on the platform with the
/// family background, or the Mercedes star when there's no photo.
@MainActor
final class VehicleHeaderView {
    let widget: Widget
    private weak var main: MainWindow?
    private var vehicle: Vehicle?
    private var views: [ShowroomView] = []
    private var selection = ShowroomView.coverAngle
    private var dragAngle: Int?
    private var dragStart: Int?
    private var task: Task<Void, Never>?
    private var decoded: [URL: PixelBuffer] = [:]
    private let area: Widget
    private let star: Widget
    private var ratio = 0.0
    private let sizer: Widget

    init() {
        star = Assets.icon(ImageResource.mercedesStar, size: 72, ["merche-star"])
        area = UI.drawing(width: 300, height: 115) { _, _, _ in }
        // A transparent picture sizes the header by width (height-for-width), like
        // aspectRatio(contentMode: .fit) on macOS. The photo and the star draw on top.
        sizer = gtk_picture_new()!
        gtk_picture_set_can_shrink(cast(sizer), 1)
        gtk_picture_set_content_fit(cast(sizer), GTK_CONTENT_FIT_FILL)
        gtk_widget_set_hexpand(sizer, 1)
        let overlay = gtk_overlay_new()!
        gtk_overlay_set_child(cast(overlay), sizer)
        gtk_overlay_add_overlay(cast(overlay), area)
        gtk_overlay_add_overlay(cast(overlay), star)
        gtk_overlay_set_clip_overlay(cast(overlay), area, 1)
        widget = UI.vbox()
        g_object_ref_sink(UnsafeMutableRawPointer(widget))
        UI.append(widget, overlay)
        gtk_widget_set_halign(star, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(star, GTK_ALIGN_CENTER)
        gtk_widget_set_hexpand(area, 1)
        gtk_widget_set_vexpand(area, 1)
        gtk_drawing_area_set_draw_func(cast(area), { _, cairo, width, height, data in
            let header = Unmanaged<VehicleHeaderView>.fromOpaque(data!).takeUnretainedValue()
            MainActor.assumeIsolated { header.draw(cairo!, Double(width), Double(height)) }
        }, Unmanaged.passUnretained(self).toOpaque(), nil)
        addRotation()
    }

    private var photo: VehiclePhoto? {
        if let dragAngle, let view = views.first(where: { $0.degrees == dragAngle }) { return view.photo }
        let fixed = views.min { ShowroomView.distance($0.degrees, selection) < ShowroomView.distance($1.degrees, selection) }
        guard let vehicle else { return nil }
        return fixed?.photo ?? main?.store.images[vehicle.id]?[.exterior]
    }

    /// Loads the showroom views for a newly selected vehicle, as VehicleHeader.load() does.
    func load(_ vehicle: Vehicle, main: MainWindow) {
        task?.cancel()
        self.main = main
        self.vehicle = vehicle
        views = []
        decoded = [:]
        dragAngle = nil
        let store = main.store
        guard store.source == .service else { return refresh() }
        selection = store.headerAngle(for: vehicle.id) ?? ShowroomView.coverAngle
        task = Task { [weak self] in
            do {
                let series = try await store.showroomViews(for: vehicle.id) { self?.views = $0; self?.refresh() }
                if !series.isEmpty { self?.views = series }
            } catch is CancellationError {
                return
            } catch {
                // Keep the cached photo if the catalog request fails.
            }
            if self?.views.isEmpty == true && !Task.isCancelled {
                await store.loadImage(.exterior, for: vehicle.id)
            }
            self?.refresh()
        }
        refresh()
    }

    /// Shows the photo or the star with the aspect ratio VehicleHeader uses.
    func refresh() {
        let photo = photo
        var ratio = 2.6
        if let photo, !photo.hasTransparency, photo.pixels.height > 0 {
            ratio = min(2.6, 1.5 * photo.pixels.width / photo.pixels.height)
        }
        if ratio != self.ratio {
            self.ratio = ratio
            if let texture = Self.placeholder(ratio: ratio) {
                gtk_picture_set_paintable(cast(sizer), texture)
                g_object_unref(texture)
            }
        }
        gtk_widget_set_visible(star, photo == nil ? 1 : 0)
        gtk_widget_set_tooltip_text(area, views.count > 1 ? tr("Arrastra horizontalmente para girar el vehículo") : nil)
        gtk_widget_set_cursor_from_name(area, views.count > 1 ? "grab" : nil)
        gtk_widget_queue_draw(area)
    }

    /// A transparent texture whose intrinsic size has the header's aspect ratio.
    private static func placeholder(ratio: Double) -> OpaquePointer? {
        let height = 40, width = Int((40 * ratio).rounded())
        let stride = width * 4
        let bytes = [UInt8](repeating: 0, count: stride * height)
        let data = bytes.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(data) }
        return gdk_memory_texture_new(Int32(width), Int32(height), GDK_MEMORY_R8G8B8A8, data, gsize(stride))
    }

    private func pixels(_ photo: VehiclePhoto) -> PixelBuffer? {
        if let cached = decoded[photo.id] { return cached }
        let buffer = PixelBuffer(photo.original)
        decoded[photo.id] = buffer
        return buffer
    }

    private func draw(_ cairo: OpaquePointer, _ width: Double, _ height: Double) {
        guard let photo, let image = pixels(photo), let vehicle else { return }
        let pixelWidth = Double(image.width), pixelHeight = Double(image.height)
        guard pixelWidth > 0, pixelHeight > 0 else { return }
        if !photo.hasTransparency {
            // In the 16:9 showroom image the vehicle body sits below center.
            // Crop mostly from the ceiling and leave some floor below the wheels.
            let drawnHeight = width * pixelHeight / pixelWidth
            let offset = -max(0, drawnHeight - height) * 0.84
            cairo_rectangle(cairo, 0, 0, width, height)
            cairo_clip(cairo)
            UI.paint(image.pixbuf, in: cairo, x: 0, y: offset, width: width, height: drawnHeight)
            return
        }
        // A cut-out photo stands on the platform, over the family background fading downwards.
        if let platform = Assets.pixbuf(ImageResource.platform) { Self.cover(platform, cairo, width, height) }
        if let background = Assets.pixbuf(VehicleFamily(vehicle).background) {
            cairo_push_group(cairo)
            Self.cover(background, cairo, width, height)
            cairo_pop_group_to_source(cairo)
            let fade = cairo_pattern_create_linear(0, 0, 0, height)
            cairo_pattern_add_color_stop_rgba(fade, 0, 0, 0, 0, 1)
            cairo_pattern_add_color_stop_rgba(fade, 0.5, 0, 0, 0, 0.75)
            cairo_pattern_add_color_stop_rgba(fade, 1, 0, 0, 0, 0)
            cairo_mask(cairo, fade)
            cairo_pattern_destroy(fade)
        }
        let padding = height * 0.09
        let available = height - 2 * padding
        let scale = min(width / pixelWidth, available / pixelHeight)
        let w = pixelWidth * scale, h = pixelHeight * scale
        UI.paint(image.pixbuf, in: cairo, x: (width - w) / 2, y: padding + (available - h) / 2, width: w, height: h)
    }

    private static func cover(_ pixbuf: OpaquePointer, _ cairo: OpaquePointer, _ width: Double, _ height: Double) {
        let w = Double(gdk_pixbuf_get_width(pixbuf)), h = Double(gdk_pixbuf_get_height(pixbuf))
        let scale = max(width / w, height / h)
        cairo_save(cairo)
        cairo_rectangle(cairo, 0, 0, width, height)
        cairo_clip(cairo)
        UI.paint(pixbuf, in: cairo, x: (width - w * scale) / 2, y: (height - h * scale) / 2, width: w * scale, height: h * scale)
        cairo_restore(cairo)
    }

    // MARK: - Rotation

    private func addRotation() {
        let drag = gtk_gesture_drag_new()!
        let data = Unmanaged.passUnretained(self).toOpaque()
        typealias Update = @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Void
        let begin: Update = { _, _, _, data in
            let header = Unmanaged<VehicleHeaderView>.fromOpaque(data!).takeUnretainedValue()
            MainActor.assumeIsolated { header.dragStart = header.currentAngle }
        }
        let update: Update = { _, dx, dy, data in
            let header = Unmanaged<VehicleHeaderView>.fromOpaque(data!).takeUnretainedValue()
            MainActor.assumeIsolated { header.dragged(dx, dy, ended: false) }
        }
        let end: Update = { _, dx, dy, data in
            let header = Unmanaged<VehicleHeaderView>.fromOpaque(data!).takeUnretainedValue()
            MainActor.assumeIsolated { header.dragged(dx, dy, ended: true) }
        }
        g_signal_connect_data(UnsafeMutableRawPointer(drag), "drag-begin", unsafeBitCast(begin, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(UnsafeMutableRawPointer(drag), "drag-update", unsafeBitCast(update, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(UnsafeMutableRawPointer(drag), "drag-end", unsafeBitCast(end, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))
        gtk_widget_add_controller(area, cast(drag))
    }

    private var currentAngle: Int? {
        views.min { ShowroomView.distance($0.degrees, selection) < ShowroomView.distance($1.degrees, selection) }?.degrees
    }

    /// Dragging one header width turns the car once, as on macOS.
    private func dragged(_ dx: Double, _ dy: Double, ended: Bool) {
        guard views.count > 1, let start = dragStart else { return }
        var destination: Int?
        if abs(dx) > abs(dy), abs(dx) >= 3 {
            destination = ShowroomView.angle(from: start, offset: dx, width: Double(gtk_widget_get_width(area)),
                                             availableAngles: views.map(\.degrees))
        }
        if ended {
            dragAngle = nil
            dragStart = nil
            if let destination, destination != start, let vehicle {
                selection = destination
                main?.store.saveAngle(destination, for: vehicle.id)
            }
        } else {
            dragAngle = destination
        }
        refresh()
    }
}
#endif
