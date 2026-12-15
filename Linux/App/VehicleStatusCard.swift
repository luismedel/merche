#if os(Linux)
import CAdwaita
import Foundation

/// The vehicle status card from Merche/TelemetryCardView.swift: on the Summary page,
/// tabs for tyres, windows, doors, roof and climate around the vehicle's top view;
/// on the Telemetry page, one card per group without the diagram.
@MainActor
enum VehicleStatusCard {
    private static let diagramHeight: Int32 = 236
    private static let carSpace: Int32 = 170

    /// The tabbed card for the Summary page.
    static func summary(cards: [TelemetryCard], selection: VehicleGroup?, photo: VehiclePhoto?,
                        select: @escaping @MainActor (VehicleGroup) -> Void, open: @escaping @MainActor (SignalRow) -> Void) -> Widget? {
        guard let current = cards.first(where: { $0.group == selection }) ?? cards.first else { return nil }
        let card = UI.vbox(spacing: 0, ["merche-status-card"])
        UI.append(card, tabs(cards, active: current.group, select: select))
        content(current, cards: cards, photo: photo, inOverview: true, open: open).forEach { UI.append(card, $0) }
        return card
    }

    /// A card for one group on the Telemetry page.
    static func group(_ details: TelemetryCard, open: @escaping @MainActor (SignalRow) -> Void) -> Widget {
        let card = UI.vbox(spacing: 0, ["merche-status-card"])
        let header = UI.hbox(spacing: 10)
        gtk_widget_set_margin_start(header, 17)
        gtk_widget_set_margin_end(header, 17)
        gtk_widget_set_margin_top(header, 16)
        UI.append(header, groupIcon(details.group, size: 21, ["merche-blue"]), UI.label(tr(details.group.rawValue), ["merche-card-title"], wrap: false))
        UI.append(card, header)
        content(details, cards: [details], photo: nil, inOverview: false, open: open).forEach { UI.append(card, $0) }
        return card
    }

    // MARK: - Tabs

    private static func tabs(_ cards: [TelemetryCard], active: VehicleGroup, select: @escaping @MainActor (VehicleGroup) -> Void) -> Widget {
        let row = UI.hbox(spacing: 0, ["merche-status-tabs"])
        gtk_box_set_homogeneous(cast(row), 1)
        for details in cards {
            let group = details.group
            let label = UI.hbox(spacing: 7)
            gtk_widget_set_halign(label, GTK_ALIGN_CENTER)
            UI.append(label, groupIcon(group, size: 19), UI.label(tabName(group), ["merche-tab-label"], wrap: false))
            if details.hasWarning { UI.append(label, UI.label("●", ["merche-warning-dot"], wrap: false)) }
            let button = gtk_button_new()!
            gtk_button_set_child(cast(button), label)
            UI.style(button, ["flat", "merche-tab"] + (group == active ? ["merche-tab-active"] : []))
            gtk_widget_set_tooltip_text(button, tr(group.rawValue) + (details.hasWarning ? tr(" · Hay avisos") : ""))
            on(button, "clicked") { select(group) }
            UI.append(row, button)
        }
        return row
    }

    static func tabName(_ group: VehicleGroup) -> String {
        switch group {
        case .openings: tr("Ventanillas")
        case .doors: tr("Puertas")
        case .roof: tr("Techo")
        case .cabin: tr("Clima")
        default: tr(group.rawValue)
        }
    }

    static func groupIcon(_ group: VehicleGroup, size: Int32, _ classes: [String] = []) -> Widget {
        let resource: ImageResource? = switch group {
        case .tires: .tirePressure
        case .openings: .carBody
        case .doors: .locked
        case .roof: .sunroof
        case .cabin: .climateControl
        case .fuel: .refueling
        case .adBlue: .adBlueLevel
        case .oil: nil
        case .maintenance: .workshopService
        }
        if let resource { return Assets.icon(resource, size: size, classes) }
        let image = gtk_image_new_from_icon_name("dialog-information-symbolic")!
        gtk_image_set_pixel_size(cast(image), size)
        UI.style(image, classes)
        return image
    }

    // MARK: - Content

    private typealias Zones = [VehiclePosition?: [CardReading]]

    private static func content(_ details: TelemetryCard, cards: [TelemetryCard], photo: VehiclePhoto?, inOverview: Bool,
                                open: @escaping @MainActor (SignalRow) -> Void) -> [Widget] {
        let zones = Dictionary(grouping: details.readings, by: \.position)
        let central = VehiclePosition.allCases.filter { !$0.sideView }.flatMap { zones[$0] ?? [] }
        let sideViews = VehiclePosition.sides.contains { zones[$0.position] != nil }
        let generalOnly = !sideViews && central.isEmpty
        var parts: [Widget] = []
        if inOverview {
            let diagram = gtk_grid_new()!
            gtk_grid_set_column_spacing(cast(diagram), 0)
            gtk_widget_set_margin_start(diagram, 10)
            gtk_widget_set_margin_end(diagram, 10)
            gtk_widget_set_margin_top(diagram, 12)
            gtk_widget_set_margin_bottom(diagram, 12)
            let car = carDrawing(details, cards: cards, zones: zones, photo: photo)
            if sideViews {
                for (row, pair) in [(VehiclePosition.frontLeft, VehiclePosition.frontRight), (.rearLeft, .rearRight)].enumerated() {
                    for (column, position) in [(0, pair.0), (2, pair.1)] {
                        let readings = (zones[position] ?? []).sorted { $0.primary && !$1.primary }
                        let side = sideView(position, readings: readings, group: details.group, open: open)
                        gtk_widget_set_size_request(side, -1, diagramHeight / 2)
                        gtk_grid_attach(cast(diagram), side, Int32(column), Int32(row), 1, 1)
                    }
                }
                gtk_grid_attach(cast(diagram), car, 1, 0, 1, 2)
            } else {
                let readings = generalOnly ? zones[nil] ?? [] : central
                let half = (readings.count + 1) / 2
                for (column, part) in [(0, Array(readings.prefix(half))), (2, Array(readings.dropFirst(half)))] {
                    let side = UI.vbox(spacing: 22)
                    gtk_widget_set_valign(side, GTK_ALIGN_CENTER)
                    gtk_widget_set_hexpand(side, 1)
                    for reading in part {
                        let item = UI.vbox(spacing: 4)
                        let caption = UI.label(caption(reading, neighbors: readings), ["dim-label"], wrap: true)
                        gtk_label_set_justify(cast(caption), GTK_JUSTIFY_CENTER)
                        gtk_label_set_xalign(cast(caption), 0.5)
                        UI.append(item, caption, value(reading, group: details.group, highlighted: true, center: true))
                        UI.append(side, clickable(item, reading.row, open: open))
                    }
                    gtk_grid_attach(cast(diagram), side, Int32(column), 0, 1, 1)
                }
                gtk_grid_attach(cast(diagram), car, 1, 0, 1, 1)
            }
            gtk_widget_set_size_request(diagram, -1, diagramHeight)
            parts.append(diagram)
            if sideViews && !central.isEmpty {
                let separator = gtk_separator_new(GTK_ORIENTATION_HORIZONTAL)!
                gtk_widget_set_margin_start(separator, 16)
                gtk_widget_set_margin_end(separator, 16)
                parts.append(separator)
                let grid = data(central, group: details.group, inOverview: true, inFooter: false, open: open)
                UI.margins(grid, 12)
                parts.append(grid)
            }
        } else {
            let grid = data(details.readings, group: details.group, inOverview: false, inFooter: true, open: open)
            UI.margins(grid, 17)
            parts.append(grid)
        }
        if inOverview, !generalOnly, let general = zones[nil] {
            let footer = data(general, group: details.group, inOverview: true, inFooter: true, open: open)
            let box = UI.vbox(spacing: 0, ["merche-status-footer"])
            gtk_widget_set_margin_start(footer, 17)
            gtk_widget_set_margin_end(footer, 17)
            gtk_widget_set_margin_top(footer, 11)
            gtk_widget_set_margin_bottom(footer, 11)
            UI.append(box, footer)
            parts.append(box)
        }
        return parts
    }

    private static func sideView(_ position: VehiclePosition, readings: [CardReading], group: VehicleGroup,
                                 open: @escaping @MainActor (SignalRow) -> Void) -> Widget {
        let box = UI.vbox(spacing: 4)
        gtk_widget_set_valign(box, GTK_ALIGN_CENTER)
        gtk_widget_set_hexpand(box, 1)
        if !readings.isEmpty { UI.append(box, centered(UI.label(tr(position.rawValue), ["dim-label"], wrap: false))) }
        for reading in readings {
            let item = UI.vbox(spacing: 3)
            if requiresLabel(reading) { UI.append(item, centered(UI.label(reading.label, ["caption", "dim-label"], wrap: false))) }
            if let branch = branchSuffix(reading, neighbors: readings) {
                let line = UI.hbox(spacing: 4)
                gtk_widget_set_halign(line, GTK_ALIGN_CENTER)
                UI.append(line, UI.label(branch, ["caption", "dim-label"], wrap: false), value(reading, group: group, highlighted: false, center: true))
                UI.append(item, line)
            } else {
                UI.append(item, value(reading, group: group, highlighted: reading.primary, center: true))
            }
            if group == .tires, reading.primary, let timestamp = reading.row.reading?.observedAt {
                UI.append(item, centered(UI.label(formattedDate(timestamp), ["merche-caption2", "dim-label", "numeric"], wrap: false)))
            }
            UI.append(box, clickable(item, reading.row, open: open))
        }
        return box
    }

    /// Readings in a grid, or a single "Última medición" line in the footer.
    private static func data(_ readings: [CardReading], group: VehicleGroup, inOverview: Bool, inFooter: Bool,
                             open: @escaping @MainActor (SignalRow) -> Void) -> Widget {
        if inFooter, readings.count == 1, let unique = readings.first {
            let line = UI.hbox(spacing: 6)
            if unique.label == tr("Última medición") {
                UI.append(line, styled(gtk_image_new_from_icon_name("alarm-symbolic")!, ["dim-label"]))
            }
            let caption = UI.label(caption(unique, neighbors: readings), ["dim-label"], wrap: false)
            gtk_widget_set_hexpand(caption, 1)
            UI.append(line, caption, value(unique, group: group, highlighted: false, center: false))
            return clickable(line, unique.row, open: open)
        }
        let flow = gtk_flow_box_new()!
        gtk_flow_box_set_selection_mode(cast(flow), GTK_SELECTION_NONE)
        gtk_flow_box_set_column_spacing(cast(flow), 10)
        gtk_flow_box_set_row_spacing(cast(flow), 12)
        gtk_flow_box_set_homogeneous(cast(flow), 1)
        let columns = inOverview && readings.count <= 3 ? max(1, readings.count) : 6
        gtk_flow_box_set_min_children_per_line(cast(flow), guint(inOverview && readings.count <= 3 ? columns : 1))
        gtk_flow_box_set_max_children_per_line(cast(flow), guint(columns))
        for reading in readings {
            let item = UI.vbox(spacing: 4)
            gtk_widget_set_size_request(item, inFooter || readings.count != 3 ? 136 : 96, -1)
            let caption = UI.label([captionText(reading), branchSuffix(reading, neighbors: readings)].compactMap { $0 }.joined(separator: " · "),
                                   ["caption", "dim-label"])
            if inOverview { gtk_label_set_xalign(cast(caption), 0.5); gtk_label_set_justify(cast(caption), GTK_JUSTIFY_CENTER) }
            UI.append(item, caption, value(reading, group: group, highlighted: false, center: inOverview))
            gtk_flow_box_append(cast(flow), clickable(item, reading.row, open: open))
        }
        return flow
    }

    private static func value(_ reading: CardReading, group: VehicleGroup, highlighted: Bool, center: Bool) -> Widget {
        let box = UI.hbox(spacing: 4)
        gtk_widget_set_halign(box, center ? GTK_ALIGN_CENTER : GTK_ALIGN_START)
        if highlighted, group == .tires, let measurement = reading.row.reading, let n = measurement.magnitude,
           measurement.format(n) == reading.text {
            UI.append(box, UI.label(formattedNumber(n), ["merche-tire-value"], wrap: false))
            if !measurement.unitSymbol.isEmpty { UI.append(box, UI.label(measurement.unitSymbol, ["dim-label", "merche-unit"], wrap: false)) }
            gtk_widget_set_valign(box, GTK_ALIGN_BASELINE_FILL)
            return box
        }
        if let temperature = reading.temperature {
            let column = UI.vbox(spacing: 2)
            UI.append(column, UI.label(temperature, highlighted ? ["merche-reading-primary"] : ["merche-reading-medium"], wrap: false))
            if let activity = reading.activity { UI.append(column, UI.label(activity, ["caption", "dim-label"], wrap: false)) }
            UI.append(box, column)
            return box
        }
        if reading.row.bodyPart == .doorLock, let status = reading.row.displayState, let icon = statusIcon(status.icon, size: 13) {
            UI.append(box, icon)
        }
        var classes = [highlighted ? "merche-reading-primary" : "merche-reading", "numeric"]
        switch reading.warning {
        case .warning: classes.append("merche-warning-text")
        case .alert: classes.append("error")
        default: break
        }
        UI.append(box, UI.label(reading.text, classes, wrap: false))
        return box
    }

    /// The icon of a display state: an asset, or the closest GNOME icon for an SF Symbol.
    static func statusIcon(_ icon: DisplayState.Icon, size: Int32) -> Widget? {
        switch icon {
        case .asset(let resource): return Assets.icon(resource, size: size)
        case .system(let name):
            // The SF Symbols in Merche/SignalPresentation.swift and Merche/Openings.swift.
            let names = ["questionmark.circle": "dialog-question-symbolic", "exclamationmark.triangle": "dialog-warning-symbolic",
                         "exclamationmark.triangle.fill": "dialog-warning-symbolic", "minus.circle": "list-remove-symbolic",
                         "arrow.up.arrow.down": "view-sort-descending-symbolic", "checkmark.circle": "object-select-symbolic",
                         "checkmark.circle.fill": "emblem-ok-symbolic", "circle": "radio-symbolic",
                         "lock.open": "changes-allow-symbolic", "lock.fill": "changes-prevent-symbolic",
                         "car.window.right": "window-maximize-symbolic", "car.side": "window-maximize-symbolic"]
            guard let gnome = names[name] else { return nil }
            let image = gtk_image_new_from_icon_name(gnome)!
            gtk_image_set_pixel_size(cast(image), size)
            return image
        }
    }

    // MARK: - Captions, like the private CardReading extension on macOS

    private static func captionText(_ reading: CardReading) -> String {
        switch reading.position {
        case .hood: tr("Capó")
        case .tailgate: reading.primary ? tr("Portón") : tr("Cierre del portón")
        case .frontCenter, .rearCenter: reading.temperature == nil ? reading.label : reading.position.map { tr($0.rawValue) } ?? reading.label
        default: reading.label
        }
    }

    private static func requiresLabel(_ reading: CardReading) -> Bool {
        guard !reading.primary, reading.row.bodyPart != .doorLock else { return false }
        return reading.row.enumValue?.kind != "TireMarkerEnumAttribute$TireMarker" || reading.row.normalizedKey.contains("inner")
    }

    private static func branchSuffix(_ reading: CardReading, neighbors: [CardReading]) -> String? {
        let duplicate = neighbors.contains { $0.row.branch != reading.row.branch && captionText($0) == captionText(reading) }
        return duplicate ? reading.row.branchSuffix : nil
    }

    private static func caption(_ reading: CardReading, neighbors: [CardReading]) -> String {
        [captionText(reading), branchSuffix(reading, neighbors: neighbors)].compactMap { $0 }.joined(separator: " · ")
    }

    private static func centered(_ label: Widget) -> Widget {
        gtk_label_set_xalign(cast(label), 0.5)
        gtk_widget_set_halign(label, GTK_ALIGN_CENTER)
        return label
    }

    /// In debug mode a reading opens its details, like InspectableReading on macOS. It always shows the macOS tooltip.
    private static func clickable(_ content: Widget, _ row: SignalRow, open: @escaping @MainActor (SignalRow) -> Void) -> Widget {
        let tooltip = [row.titleWithBranch, row.reading?.observedAt.map(formattedDate)].compactMap { $0 }.joined(separator: " · ")
        guard MainWindow.debug else {
            gtk_widget_set_tooltip_text(content, tooltip)
            return content
        }
        let button = gtk_button_new()!
        gtk_button_set_child(cast(button), content)
        UI.style(button, ["flat", "merche-reading-button"])
        gtk_widget_set_tooltip_text(button, tooltip)
        on(button, "clicked") { open(row) }
        return button
    }

    // MARK: - Car diagram

    private static func carDrawing(_ details: TelemetryCard, cards: [TelemetryCard], zones: Zones, photo: VehiclePhoto?) -> Widget {
        guard let photo, let silhouette = photo.mapSilhouette, let base = PixelBuffer(silhouette) else {
            let star = Assets.icon(ImageResource.mercedesStar, size: 72, ["merche-star"])
            gtk_widget_set_size_request(star, carSpace, diagramHeight)
            return star
        }
        let layers = details.layers.compactMap { photo.topViewLayers[$0] }.compactMap { layer in
            PixelBuffer(layer.image).map { (layer.frameRect, $0) }
        }
        // Use the same scale on every tab, including when a door or the tailgate extends outward.
        let bounds = cards.flatMap(\.layers).compactMap { photo.topViewLayers[$0]?.frameRect }
            .reduce(CGRect(x: 0, y: 0, width: 1, height: 1)) { $0.union($1) }
        let maxWidth = min(108, 80 / max(0.5 - bounds.minX, bounds.maxX - 0.5))
        let maxHeight = 112 / max(0.5 - bounds.minY, bounds.maxY - 0.5)
        let scale = min(maxWidth / Double(base.width), maxHeight / Double(base.height))
        let width = Double(base.width) * scale, height = Double(base.height) * scale
        let warnings: [(CGPoint, (Double, Double, Double))] = VehiclePosition.allCases.compactMap { position in
            guard let readings = zones[position] else { return nil }
            let tones = readings.compactMap(\.warning)
            let color = tones.contains(.alert) ? (1.0, 0.23, 0.19) : tones.contains(.warning) ? (1.0, 0.58, 0.0) : nil
            return color.map { (position.anchorPoint(in: details.group, photo: photo), $0) }
        }
        let area = UI.drawing(width: carSpace, height: diagramHeight) { cairo, w, h in
            let x = (w - width) / 2, y = (h - height) / 2
            // A soft shadow under the car, then the body and the open parts.
            cairo_save(cairo)
            cairo_translate(cairo, x + width / 2, y + height / 2 + 4)
            cairo_scale(cairo, width / 2, height / 2)
            let shadow = cairo_pattern_create_radial(0, 0, 0.6, 0, 0, 1.05)
            cairo_pattern_add_color_stop_rgba(shadow, 0, 0, 0, 0, Assets.isDark ? 0.46 : 0.23)
            cairo_pattern_add_color_stop_rgba(shadow, 1, 0, 0, 0, 0)
            cairo_set_source(cairo, shadow)
            cairo_arc(cairo, 0, 0, 1.05, 0, 2 * .pi)
            cairo_fill(cairo)
            cairo_pattern_destroy(shadow)
            cairo_restore(cairo)
            UI.paint(base.pixbuf, in: cairo, x: x, y: y, width: width, height: height)
            for (rect, layer) in layers {
                UI.paint(layer.pixbuf, in: cairo, x: x + width * rect.minX, y: y + height * rect.minY,
                         width: width * rect.width, height: height * rect.height)
            }
            for (point, color) in warnings {
                let cx = x + width * point.x, cy = y + height * point.y
                cairo_set_source_rgba(cairo, color.0, color.1, color.2, 0.22)
                cairo_arc(cairo, cx, cy, 9.5, 0, 2 * .pi)
                cairo_fill(cairo)
                cairo_set_source_rgba(cairo, color.0, color.1, color.2, 1)
                cairo_arc(cairo, cx, cy, 4.5, 0, 2 * .pi)
                cairo_fill_preserve(cairo)
                cairo_set_source_rgba(cairo, 1, 1, 1, 1)
                cairo_set_line_width(cairo, 1.5)
                cairo_stroke(cairo)
            }
        }
        gtk_widget_set_can_target(area, 0)
        return area
    }
}

/// The battery gauge in the battery card, like VehicleBattery on macOS.
@MainActor
enum BatteryGauge {
    static func widget(_ charge: VehicleCharge) -> Widget {
        let layer: ImageResource = switch charge.status {
        case .charging: .batteryCharging
        case .error: .batteryError
        case .pause, .level: .batteryPaused
        }
        let area = UI.drawing(width: 29, height: 54) { cairo, w, h in
            guard let base = Assets.pixbuf(ImageResource.batteryBase) else { return }
            // The battery layers measure 496 × 920. The ten cells span y=34 to y=628.
            let height = h, width = height * 496 / 920
            let x = (w - width) / 2
            UI.paint(base, in: cairo, x: x, y: 0, width: width, height: height)
            let scale = height / 920
            if charge.percentage > 0, let fill = Assets.pixbuf(layer) {
                let visible = scale * (292 + 594 * charge.percentage / 100)
                cairo_save(cairo)
                cairo_rectangle(cairo, x, height - visible, width, visible)
                cairo_clip(cairo)
                UI.paint(fill, in: cairo, x: x, y: 0, width: width, height: height)
                cairo_restore(cairo)
            }
            if let limit = charge.limit, let marker = Assets.pixbuf(ImageResource.batteryLimit) {
                UI.paint(marker, in: cairo, x: x, y: scale * (100 - limit) * 5.75, width: width, height: height)
            }
        }
        gtk_widget_set_valign(area, GTK_ALIGN_START)
        return area
    }
}

/// Adds CSS classes and returns the widget, for building widgets inline.
@MainActor private func styled(_ widget: Widget, _ classes: [String]) -> Widget {
    UI.style(widget, classes)
    return widget
}
#endif
