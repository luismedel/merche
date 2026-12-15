#if os(Linux)
import CAdwaita
import Foundation

/// The map with the vehicle's last position, like VehicleMap in Merche/VehicleMap.swift.
/// It draws OpenStreetMap tiles with cairo and the vehicle at its real size when a top
/// view silhouette and heading are known, as the macOS annotation does.
@MainActor
enum VehicleMapView {
    /// Zoom and panning per vehicle, so the Summary page can rebuild without resetting the map.
    private static var states: [String: MapState] = [:]
    private static var stylesLoaded = false

    /// The largest latitude Web Mercator tiles cover.
    static let maximumLatitude = 85.051_128_78

    /// Web Mercator pixel coordinates at `zoom`, or nil outside the range the tiles cover.
    static func project(latitude: Double, longitude: Double, zoom: Int) -> (x: Double, y: Double)? {
        guard latitude.isFinite, longitude.isFinite, abs(latitude) <= maximumLatitude, abs(longitude) <= 180 else { return nil }
        let scale = MapTiles.size * pow(2, Double(zoom))
        let radians = latitude * .pi / 180
        let x = (longitude + 180) / 360 * scale
        let y = (1 - log(tan(radians) + 1 / cos(radians)) / .pi) / 2 * scale
        guard x.isFinite, y.isFinite else { return nil }
        return (x, y)
    }

    /// The map, or nil for a location outside Web Mercator's range (beyond about ±85.05°),
    /// where the Summary page shows the coordinates as text instead.
    static func widget(vehicle: Vehicle, location: VehicleLocation, silhouette: Data?) -> Widget? {
        guard project(latitude: location.latitude, longitude: location.longitude, zoom: 0) != nil else { return nil }
        if !stylesLoaded {
            stylesLoaded = true
            UI.loadStyles("""
                .merche-map { border-radius: 8px; }
                .merche-map-attribution { font-size: 9px; padding: 1px 5px; color: #222;
                                          background: alpha(white, 0.8); border-top-left-radius: 4px; }
                """)
        }
        let state = states[vehicle.id] ?? MapState()
        if states[vehicle.id] == nil { states[vehicle.id] = state }
        // Recentre when the vehicle moves, unless the user panned away.
        if let previous = state.location, previous != location, state.offset == (0, 0) { state.zoom = MapState.defaultZoom }
        state.location = location
        let canvas = MapCanvas(state: state, location: location, silhouette: silhouette.flatMap(MapCanvas.surface),
                               name: vehicle.licensePlate ?? vehicle.name, dimensions: MapSize.vehicleSpecific(vehicle))

        let card = UI.card(spacing: 10)
        let header = UI.hbox(spacing: 8)
        let title = UI.hbox(spacing: 8)
        gtk_widget_set_hexpand(title, 1)
        UI.append(title, Assets.icon(ImageResource.carLocation, size: 22), UI.label(tr("Última ubicación"), ["heading"], wrap: false))
        UI.append(header, title)
        if let timestamp = location.observedAt {
            let date = UI.label(formattedDate(timestamp), ["caption", "dim-label"], wrap: false)
            gtk_widget_set_valign(date, GTK_ALIGN_CENTER)
            UI.append(header, date)
        }
        let center = gtk_button_new()!
        if let texture = Assets.texture(ImageResource.carMarker) {
            // A GtkImage keeps the 256-pixel marker at icon size; a GtkPicture would grow to it.
            let marker = gtk_image_new_from_paintable(cast(texture))!
            gtk_image_set_pixel_size(cast(marker), 20)
            gtk_button_set_child(cast(center), marker)
        } else {
            gtk_button_set_icon_name(cast(center), "find-location-symbolic")
        }
        gtk_widget_set_tooltip_text(center, tr("Centrar en el vehículo"))
        UI.style(center, ["flat"])
        on(center, "clicked") { canvas.recenter() }
        let open = UI.iconButton("adw-external-link-symbolic", tooltip: tr("Abrir en el mapa")) {
            let url = "https://www.openstreetmap.org/?mlat=\(location.latitude)&mlon=\(location.longitude)#map=18/\(location.latitude)/\(location.longitude)"
            let launcher = gtk_uri_launcher_new(url)!
            gtk_uri_launcher_launch(launcher, nil, nil, nil, nil)
            g_object_unref(launcher)
        }
        UI.style(open, ["flat"])
        UI.append(header, center, open)
        UI.append(card, header, canvas.widget)
        return card
    }
}

/// The zoom level and panning offset of one vehicle's map.
@MainActor
private final class MapState {
    static let defaultZoom = 18
    var zoom = defaultZoom
    /// The view centre's offset from the vehicle, in pixels at the current zoom.
    var offset = (x: 0.0, y: 0.0)
    var location: VehicleLocation?
}

/// The drawn map: tiles, the vehicle marker with its name, zoom buttons and attribution.
@MainActor
private final class MapCanvas {
    let widget: Widget
    private let area: Widget
    private let state: MapState
    private let location: VehicleLocation
    private let silhouette: OpaquePointer?
    private let name: String
    private let dimensions: MapSize
    private var dragStart = (x: 0.0, y: 0.0)

    private static let height: Int32 = 230
    private static var silhouettes: [String: OpaquePointer] = [:]

    init(state: MapState, location: VehicleLocation, silhouette: OpaquePointer?, name: String, dimensions: MapSize) {
        self.state = state
        self.location = location
        self.silhouette = silhouette
        self.name = name
        self.dimensions = dimensions
        area = gtk_drawing_area_new()!
        gtk_drawing_area_set_content_height(cast(area), Self.height)
        gtk_widget_set_hexpand(area, 1)
        let detail = location.heading.map { tr("Rumbo %@°", formattedNumber($0)) } ?? tr("Sin rumbo recibido")
        gtk_widget_set_tooltip_text(area, name + " · " + detail)

        let overlay = gtk_overlay_new()!
        gtk_overlay_set_child(cast(overlay), area)
        UI.style(overlay, ["merche-map"])
        gtk_widget_set_overflow(overlay, GTK_OVERFLOW_HIDDEN)
        let zoom = UI.vbox(spacing: 0, ["linked"])
        gtk_widget_set_halign(zoom, GTK_ALIGN_END)
        gtk_widget_set_valign(zoom, GTK_ALIGN_START)
        UI.margins(zoom, 8)
        let zoomIn = UI.iconButton("zoom-in-symbolic", tooltip: tr("Acercar")) {}
        let zoomOut = UI.iconButton("zoom-out-symbolic", tooltip: tr("Alejar")) {}
        UI.style(zoomIn, ["osd"])
        UI.style(zoomOut, ["osd"])
        UI.append(zoom, zoomIn, zoomOut)
        let attribution = UI.label(MapTiles.attribution, ["merche-map-attribution"], wrap: false)
        gtk_widget_set_halign(attribution, GTK_ALIGN_END)
        gtk_widget_set_valign(attribution, GTK_ALIGN_END)
        gtk_overlay_add_overlay(cast(overlay), zoom)
        gtk_overlay_add_overlay(cast(overlay), attribution)
        widget = overlay

        let holder = Unmanaged.passRetained(CanvasBox(self)).toOpaque()
        gtk_drawing_area_set_draw_func(cast(area), { _, cr, width, height, data in
            guard let data, let cr else { return }
            let canvas = Unmanaged<CanvasBox>.fromOpaque(data).takeUnretainedValue().canvas
            MainActor.assumeIsolated { canvas?.draw(cr, width: Double(width), height: Double(height)) }
        }, holder, { data in Unmanaged<CanvasBox>.fromOpaque(data!).release() })
        // The overlay keeps this canvas alive while it's shown.
        let retained = Unmanaged.passRetained(self).toOpaque()
        g_object_set_data_full(UnsafeMutablePointer<GObject>(OpaquePointer(overlay)), "merche-map", retained) { data in
            Unmanaged<MapCanvas>.fromOpaque(data!).release()
        }

        on(zoomIn, "clicked") { [weak self] in self?.zoom(by: 1) }
        on(zoomOut, "clicked") { [weak self] in self?.zoom(by: -1) }
        on(area, "unmap") { MapTiles.cancelPending() }
        let drag = gtk_gesture_drag_new()!
        connectDoubles(drag, "drag-begin") { [weak self] _, _ in
            guard let self else { return }
            self.dragStart = self.state.offset
        }
        connectDoubles(drag, "drag-update") { [weak self] dx, dy in
            guard let self else { return }
            self.state.offset = (self.dragStart.x - dx, self.dragStart.y - dy)
            gtk_widget_queue_draw(self.area)
        }
        gtk_widget_add_controller(area, cast(drag))
        let scroll = gtk_event_controller_scroll_new(GtkEventControllerScrollFlags(rawValue: GTK_EVENT_CONTROLLER_SCROLL_VERTICAL.rawValue
                                                                                   | GTK_EVENT_CONTROLLER_SCROLL_DISCRETE.rawValue))!
        // Plain scrolling keeps scrolling the page; Ctrl+scroll zooms, as embedded maps usually do.
        connectScroll(scroll) { [weak self] dy in
            let state = gtk_event_controller_get_current_event_state(scroll)
            guard state.rawValue & GDK_CONTROL_MASK.rawValue != 0 else { return false }
            self?.zoom(by: dy < 0 ? 1 : -1)
            return true
        }
        gtk_widget_add_controller(area, scroll)
    }

    func recenter() {
        state.offset = (0, 0)
        state.zoom = MapState.defaultZoom
        gtk_widget_queue_draw(area)
    }

    private func zoom(by step: Int) {
        let zoom = min(19, max(3, state.zoom + step))
        guard zoom != state.zoom else { return }
        let factor = pow(2, Double(zoom - state.zoom))
        state.offset = (state.offset.x * factor, state.offset.y * factor)
        state.zoom = zoom
        gtk_widget_queue_draw(area)
    }

    private func draw(_ cr: OpaquePointer, width: Double, height: Double) {
        let zoom = state.zoom
        // VehicleMapView.widget shows no map for locations the tiles don't cover.
        guard let vehicle = VehicleMapView.project(latitude: location.latitude, longitude: location.longitude, zoom: zoom) else { return }
        let left = vehicle.x + state.offset.x - width / 2, top = vehicle.y + state.offset.y - height / 2
        let tiles = Int(pow(2, Double(zoom)))

        cairo_set_source_rgb(cr, 0.86, 0.86, 0.84)
        cairo_paint(cr)
        let size = MapTiles.size
        for ty in Int(floor(top / size))...Int(floor((top + height) / size)) where (0..<tiles).contains(ty) {
            for tx in Int(floor(left / size))...Int(floor((left + width) / size)) {
                let key = MapTiles.Key(zoom: zoom, x: ((tx % tiles) + tiles) % tiles, y: ty)
                guard let surface = MapTiles.surface(key, ready: { [weak self] in
                    guard let self else { return }
                    gtk_widget_queue_draw(self.area)
                }) else { continue }
                cairo_set_source_surface(cr, surface, Double(tx) * size - left, Double(ty) * size - top)
                cairo_paint(cr)
            }
        }
        if Assets.isDark {
            cairo_set_source_rgba(cr, 0, 0, 0, 0.18)
            cairo_paint(cr)
        }
        drawMarker(cr, x: vehicle.x - left, y: vehicle.y - top)
    }

    /// The vehicle at scale when its silhouette and heading are known; otherwise the star
    /// or a point, like VehicleAnnotationView on macOS.
    private func drawMarker(_ cr: OpaquePointer, x: Double, y: Double) {
        let latitude = location.latitude * .pi / 180
        let metersPerPixel = 156_543.033_92 * cos(latitude) / pow(2, Double(state.zoom))
        let size = (width: dimensions.width / metersPerPixel, length: dimensions.length / metersPerPixel)
        let scaled = (8...4096).contains(size.length)
        var captionY = y + 10
        if let heading = location.heading, scaled, let silhouette {
            let imageWidth = Double(cairo_image_surface_get_width(silhouette))
            let imageHeight = Double(cairo_image_surface_get_height(silhouette))
            cairo_save(cr)
            cairo_translate(cr, x, y)
            // Compass headings grow clockwise, like cairo angles on screen.
            cairo_rotate(cr, heading * .pi / 180)
            cairo_scale(cr, size.width / imageWidth, size.length / imageHeight)
            cairo_set_source_surface(cr, silhouette, -imageWidth / 2, -imageHeight / 2)
            cairo_paint(cr)
            cairo_restore(cr)
            captionY = y + max(size.width, size.length) / 2 + 4
        } else if scaled && silhouette == nil {
            drawStar(cr, x: x, y: y, radius: 14)
            captionY = y + 18
        } else {
            cairo_arc(cr, x, y, 5.75, 0, 2 * .pi)
            cairo_set_source_rgb(cr, 0.04, 0.52, 1)
            cairo_fill_preserve(cr)
            cairo_set_source_rgb(cr, 1, 1, 1)
            cairo_set_line_width(cr, 2)
            cairo_stroke(cr)
        }
        caption(cr, centerX: x, top: captionY)
    }

    /// The Mercedes star on a white disc, like the macOS marker.
    private func drawStar(_ cr: OpaquePointer, x: Double, y: Double, radius: Double) {
        cairo_arc(cr, x, y, radius, 0, 2 * .pi)
        cairo_set_source_rgb(cr, 1, 1, 1)
        cairo_fill(cr)
        let ring = radius - 3
        cairo_set_source_rgba(cr, 0.45, 0.45, 0.45, 1)
        cairo_set_line_width(cr, 1.4)
        cairo_arc(cr, x, y, ring, 0, 2 * .pi)
        cairo_stroke(cr)
        for point in 0..<3 {
            let angle = -Double.pi / 2 + Double(point) * 2 * .pi / 3
            let tip = (x + cos(angle) * ring, y + sin(angle) * ring)
            for side in [-1.0, 1.0] {
                let base = angle + side * .pi / 3
                cairo_move_to(cr, tip.0, tip.1)
                cairo_line_to(cr, x + cos(base) * ring * 0.16, y + sin(base) * ring * 0.16)
                cairo_line_to(cr, x, y)
                cairo_close_path(cr)
            }
        }
        cairo_fill(cr)
    }

    private func caption(_ cr: OpaquePointer, centerX: Double, top: Double) {
        let layout = gtk_widget_create_pango_layout(area, nil)!
        defer { g_object_unref(layout) }
        pango_layout_set_markup(layout, "<span font_size=\"small\" weight=\"bold\">\(name.markupEscaped)</span>", -1)
        var width: Int32 = 0, height: Int32 = 0
        pango_layout_get_pixel_size(layout, &width, &height)
        let left = centerX - Double(width) / 2
        cairo_set_source_rgba(cr, 1, 1, 1, 0.9)
        cairo_rectangle(cr, left - 4, top, Double(width) + 8, Double(height))
        cairo_fill(cr)
        cairo_set_source_rgb(cr, 0.1, 0.1, 0.1)
        cairo_move_to(cr, left, top)
        pango_cairo_show_layout(cr, layout)
    }

    /// The top-view silhouette PNG as a cairo surface, cached by content.
    static func surface(_ png: Data) -> OpaquePointer? {
        let key = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        if let cached = silhouettes[key] { return cached }
        let file = URL.cachesDirectory.appending(path: "Merche/Teselas/silueta-\(key).png")
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? png.write(to: file, options: .atomic)) != nil,
              let surface = cairo_image_surface_create_from_png(file.path),
              cairo_surface_status(surface) == CAIRO_STATUS_SUCCESS else { return nil }
        silhouettes[key] = surface
        return surface
    }
}

private final class CanvasBox {
    weak var canvas: MapCanvas?
    init(_ canvas: MapCanvas) { self.canvas = canvas }
}

// MARK: - Signals with double arguments

private final class DoublesHandler {
    let action: @MainActor (Double, Double) -> Void
    init(_ action: @escaping @MainActor (Double, Double) -> Void) { self.action = action }
}

private final class ScrollHandler {
    let action: @MainActor (Double) -> Bool
    init(_ action: @escaping @MainActor (Double) -> Bool) { self.action = action }
}

/// GtkGestureDrag's drag-begin and drag-update pass two doubles.
private func connectDoubles(_ gesture: OpaquePointer, _ signal: String, _ action: @escaping @MainActor (Double, Double) -> Void) {
    let thunk: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Void = { _, x, y, data in
        let handler = Unmanaged<DoublesHandler>.fromOpaque(data!).takeUnretainedValue()
        MainActor.assumeIsolated { handler.action(x, y) }
    }
    let data = Unmanaged.passRetained(DoublesHandler(action)).toOpaque()
    g_signal_connect_data(UnsafeMutableRawPointer(gesture), signal, unsafeBitCast(thunk, to: GCallback.self), data,
                          { data, _ in Unmanaged<DoublesHandler>.fromOpaque(data!).release() }, GConnectFlags(rawValue: 0))
}

/// GtkEventControllerScroll::scroll passes dx and dy and returns whether it handled the event.
private func connectScroll(_ controller: OpaquePointer, _ action: @escaping @MainActor (Double) -> Bool) {
    let thunk: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> gboolean = { _, _, dy, data in
        let handler = Unmanaged<ScrollHandler>.fromOpaque(data!).takeUnretainedValue()
        return MainActor.assumeIsolated { handler.action(dy) } ? 1 : 0
    }
    let data = Unmanaged.passRetained(ScrollHandler(action)).toOpaque()
    g_signal_connect_data(UnsafeMutableRawPointer(controller), "scroll", unsafeBitCast(thunk, to: GCallback.self), data,
                          { data, _ in Unmanaged<ScrollHandler>.fromOpaque(data!).release() }, GConnectFlags(rawValue: 0))
}

// MARK: - Vehicle size

/// The vehicle's length and width with mirrors, like MapDimensions in Merche/VehicleMap.swift,
/// which is macOS-only because it imports MapKit.
private struct MapSize {
    let length: Double
    let width: Double

    static let generic = Self(length: 4.6, width: 2)

    static func vehicleSpecific(_ vehicle: Vehicle) -> Self {
        let fields = vehicle.fields
        let sections = [fields, fields["metadata"]?.object, fields["technicalData"]?.object,
                        fields["salesRelatedInformation"]?.object].compactMap { $0 }
        for section in sections {
            for source in [section["vehicleDimensions"]?.object, section["dimensions"]?.object, section].compactMap({ $0 }) {
                if let measurements = read(source) { return measurements }
            }
        }
        return .generic
    }

    private static func read(_ fields: [String: JSONValue]) -> Self? {
        func meters(_ names: [String], range: ClosedRange<Double>) -> Double? {
            for name in names {
                for key in [name + "Mm", name + "InMm", name] {
                    guard let itemValue = fields[key] else { continue }
                    let value = itemValue.object?["value"] ?? itemValue
                    guard let n = value.number ?? value.text.flatMap({ Double($0.replacingOccurrences(of: ",", with: ".")) }) else { continue }
                    let unitSymbol = key.hasSuffix("Mm") ? "mm" : (itemValue.object?["unit"] ?? fields["unit"])?.text?.lowercased()
                    let measurement: Double
                    switch unitSymbol {
                    case "m", "meter", "meters": measurement = n
                    case "cm", "centimeter", "centimeters": measurement = n / 100
                    case "mm", "millimeter", "millimeters": measurement = n / 1000
                    case nil: measurement = n >= 1000 ? n / 1000 : n
                    default: continue
                    }
                    if range.contains(measurement) { return measurement }
                }
            }
            return nil
        }
        guard let length = meters(["vehicleLength", "length"], range: 0.5...30),
              let width = meters(["vehicleWidthWithMirrors", "vehicleWidthIncludingMirrors", "widthWithMirrors", "widthIncludingMirrors",
                                  "vehicleWidth", "width"], range: 0.5...5),
              length >= width else { return nil }
        return Self(length: length, width: width)
    }
}
#endif
