#if os(Linux)
import CAdwaita
import Foundation

/// The history line chart, like HistoryChart in Merche/HistoryView.swift: received
/// time on the X axis, the value on a leading Y axis with its unit, one line per
/// segment, and the reading under the pointer in the caption.
@MainActor
final class HistoryChart {
    let widget: Widget
    private let area: Widget
    private let summary: Widget
    private let selection: Widget
    private let period: HistoryPeriod
    private let signal: HistorySignal
    private var selected: HistoryPoint?
    private var plot = (minX: 0.0, maxX: 0.0)

    private static let plotHeight = 150.0
    private static let top = 18.0
    private static let bottom = 20.0

    init(period: HistoryPeriod, signal: HistorySignal) {
        self.period = period
        self.signal = signal
        area = gtk_drawing_area_new()!
        gtk_drawing_area_set_content_height(cast(area), Int32(Self.top + Self.plotHeight + Self.bottom))
        gtk_widget_set_hexpand(area, 1)
        summary = UI.label("", ["caption", "dim-label", "numeric"], wrap: false)
        gtk_widget_set_hexpand(summary, 1)
        selection = UI.label("", ["caption", "dim-label", "numeric"], wrap: false)
        gtk_label_set_xalign(cast(selection), 1)
        let caption = UI.hbox(spacing: 12)
        UI.append(caption, summary, selection)
        widget = UI.vbox(spacing: 4)
        UI.append(widget, area, caption)

        gtk_label_set_text(cast(summary), tr("Hora de recepción · ")
                           + (period.numericCount == 1 ? tr("1 muestra") : tr("%@ muestras", period.numericCount)))
        let box = Unmanaged.passRetained(ChartBox(self)).toOpaque()
        gtk_drawing_area_set_draw_func(cast(area), { area, cr, width, height, data in
            guard let data, let cr else { return }
            let chart = Unmanaged<ChartBox>.fromOpaque(data).takeUnretainedValue().chart
            MainActor.assumeIsolated { chart?.draw(cr, width: Double(width), height: Double(height)) }
        }, box, { data in Unmanaged<ChartBox>.fromOpaque(data!).release() })

        let motion = gtk_event_controller_motion_new()!
        connectMotion(motion) { [weak self] x in self?.hover(x) }
        on(motion, "leave") { [weak self] in self?.hover(nil) }
        gtk_widget_add_controller(area, motion)
    }

    // MARK: - Scales

    private var domain: (lower: Date, upper: Date) {
        let lower = period.domain.lowerBound, upper = period.domain.upperBound
        return lower == upper ? (lower.addingTimeInterval(-1), upper.addingTimeInterval(1)) : (lower, upper)
    }

    private var multipleDays: Bool {
        !Calendar.current.isDate(period.domain.lowerBound, inSameDayAs: period.domain.upperBound)
    }

    private var duration: DurationUnit? { DurationUnit.resolve(key: signal.key, unitSymbol: signal.unitSymbol) }
    private var time: TelemetryTime? { TelemetryTime(key: signal.key) }

    /// Rounded ticks around the values, without forcing zero into the range.
    private var valueTicks: [Double] {
        let values = period.points.map(\.value)
        guard var low = values.min(), var high = values.max() else { return [0, 1] }
        if low == high { low -= 1; high += 1 }
        let rough = (high - low) / 4
        let magnitude = pow(10, floor(log10(rough)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * magnitude }.first { $0 >= rough } ?? 10 * magnitude
        let start = floor(low / step) * step, end = ceil(high / step) * step
        return stride(from: start, through: end + step / 2, by: step).map { $0 }
    }

    private func valueText(_ value: Double) -> String {
        if let time, let text = time.text(.decimal(value), unitSymbol: signal.unitSymbol) { return text }
        return formattedNumber(value)
    }

    private var axisTitle: String {
        if time != nil { return tr("Hora") }
        if let duration { return tr(duration.rawValue) }
        return MeasurementUnit.label(signal.unitSymbol)
    }

    /// About four time ticks on round local boundaries.
    private var timeTicks: [Date] {
        let (lower, upper) = domain
        let span = upper.timeIntervalSince(lower)
        let steps: [TimeInterval] = [60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 604800]
        let step = steps.first { span / $0 <= 5 } ?? span / 4
        let zone = TimeInterval(TimeZone.current.secondsFromGMT(for: lower))
        var tick = (floor((lower.timeIntervalSince1970 + zone) / step) + 1) * step - zone
        var ticks: [Date] = []
        while tick <= upper.timeIntervalSince1970 {
            ticks.append(Date(timeIntervalSince1970: tick))
            tick += step
        }
        return ticks
    }

    private func timeText(_ date: Date) -> String {
        let locale = Language.current.locale
        return multipleDays
            ? date.formatted(Date.FormatStyle(locale: locale).day().month(.abbreviated).hour().minute())
            : date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
    }

    // MARK: - Drawing

    private func draw(_ cr: OpaquePointer, width: Double, height: Double) {
        var color = GdkRGBA()
        gtk_widget_get_color(area, &color)
        let ticks = valueTicks
        let labels = ticks.map(valueText)
        let labelWidth = labels.map { size($0).width }.max() ?? 0
        let left = max(labelWidth + 8, size(axisTitle).width + 2)
        let endPadding = multipleDays ? 80.0 : 34.0
        let minX = left + 2, maxX = max(minX + 10, width - endPadding)
        plot = (minX, maxX)
        let minY = Self.top, maxY = Self.top + Self.plotHeight
        let (lower, upper) = domain
        let low = ticks.first ?? 0, high = ticks.last ?? 1
        func x(_ date: Date) -> Double { minX + (maxX - minX) * date.timeIntervalSince(lower) / upper.timeIntervalSince(lower) }
        func y(_ value: Double) -> Double { maxY - (maxY - minY) * (value - low) / max(high - low, .ulpOfOne) }

        // Horizontal grid lines with value labels.
        cairo_set_line_width(cr, 1)
        for (value, label) in zip(ticks, labels) {
            let lineY = floor(y(value)) + 0.5
            setColor(cr, color, alpha: 0.12)
            cairo_move_to(cr, left, lineY)
            cairo_line_to(cr, width, lineY)
            cairo_stroke(cr)
            text(cr, label, x: left - 6 - size(label).width, y: lineY - size(label).height / 2, color: color, alpha: 0.6)
        }
        text(cr, axisTitle, x: 0, y: 0, color: color, alpha: 0.6)

        // Dashed vertical grid lines with time labels.
        var dash = [2.0, 3.0]
        for tick in timeTicks {
            let lineX = floor(x(tick)) + 0.5
            setColor(cr, color, alpha: 0.18)
            cairo_set_dash(cr, &dash, 2, 0)
            cairo_move_to(cr, lineX, minY)
            cairo_line_to(cr, lineX, maxY)
            cairo_stroke(cr)
            cairo_set_dash(cr, nil, 0, 0)
            let label = timeText(tick)
            text(cr, label, x: lineX - size(label).width / 2, y: maxY + 4, color: color, alpha: 0.6)
        }

        // One line per segment, with points.
        let teal = GdkRGBA(red: 0.35, green: 0.78, blue: 0.86, alpha: 1)
        setColor(cr, teal, alpha: 1)
        cairo_set_line_width(cr, 2)
        cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
        var previous: HistoryPoint?
        for point in period.points {
            if let previous, previous.segment == point.segment {
                cairo_line_to(cr, x(point.timestamp), y(point.value))
            } else {
                cairo_move_to(cr, x(point.timestamp), y(point.value))
            }
            previous = point
        }
        cairo_stroke(cr)
        let radius = period.points.count > 40 ? 1.3 : 2.4
        for point in period.points {
            cairo_arc(cr, x(point.timestamp), y(point.value), radius, 0, 2 * .pi)
            cairo_fill(cr)
        }

        if let selected {
            setColor(cr, color, alpha: 0.5)
            cairo_set_line_width(cr, 1)
            let lineX = floor(x(selected.timestamp)) + 0.5
            cairo_move_to(cr, lineX, minY)
            cairo_line_to(cr, lineX, maxY)
            cairo_stroke(cr)
        }
    }

    private func hover(_ position: Double?) {
        let point: HistoryPoint?
        if let position, plot.maxX > plot.minX {
            let (lower, upper) = domain
            let fraction = (position - plot.minX) / (plot.maxX - plot.minX)
            let time = lower.addingTimeInterval(fraction * upper.timeIntervalSince(lower))
            point = period.points.min { abs($0.timestamp.timeIntervalSince(time)) < abs($1.timestamp.timeIntervalSince(time)) }
        } else {
            point = nil
        }
        guard point?.id != selected?.id else { return }
        selected = point
        if let point {
            let value = time?.text(.decimal(point.value), unitSymbol: signal.unitSymbol) ?? duration?.text(point.value)
                ?? [formattedNumber(point.value), MeasurementUnit.label(signal.unitSymbol)].filter { !$0.isEmpty }.joined(separator: " ")
            let date = point.timestamp.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: Language.current.locale))
            gtk_label_set_text(cast(selection), date + " · " + value)
        } else {
            gtk_label_set_text(cast(selection), "")
        }
        gtk_widget_queue_draw(area)
    }

    private func setColor(_ cr: OpaquePointer, _ color: GdkRGBA, alpha: Double) {
        cairo_set_source_rgba(cr, Double(color.red), Double(color.green), Double(color.blue), Double(color.alpha) * alpha)
    }

    private func layout(_ text: String) -> OpaquePointer {
        let layout = gtk_widget_create_pango_layout(area, nil)!
        pango_layout_set_markup(layout, "<span font_size=\"small\">\(text.markupEscaped)</span>", -1)
        return layout
    }

    private func size(_ text: String) -> (width: Double, height: Double) {
        let layout = layout(text)
        defer { g_object_unref(layout) }
        var width: Int32 = 0, height: Int32 = 0
        pango_layout_get_pixel_size(layout, &width, &height)
        return (Double(width), Double(height))
    }

    private func text(_ cr: OpaquePointer, _ text: String, x: Double, y: Double, color: GdkRGBA, alpha: Double) {
        let layout = layout(text)
        defer { g_object_unref(layout) }
        setColor(cr, color, alpha: alpha)
        cairo_move_to(cr, x, y)
        pango_cairo_show_layout(cr, layout)
    }
}

private final class ChartBox {
    weak var chart: HistoryChart?
    init(_ chart: HistoryChart) { self.chart = chart }
}

private final class MotionHandler {
    let action: @MainActor (Double) -> Void
    init(_ action: @escaping @MainActor (Double) -> Void) { self.action = action }
}

/// GtkEventControllerMotion::motion passes the pointer position as doubles.
private func connectMotion(_ controller: OpaquePointer, _ action: @escaping @MainActor (Double) -> Void) {
    let thunk: @convention(c) (UnsafeMutableRawPointer?, Double, Double, UnsafeMutableRawPointer?) -> Void = { _, x, _, data in
        let handler = Unmanaged<MotionHandler>.fromOpaque(data!).takeUnretainedValue()
        MainActor.assumeIsolated { handler.action(x) }
    }
    let data = Unmanaged.passRetained(MotionHandler(action)).toOpaque()
    g_signal_connect_data(UnsafeMutableRawPointer(controller), "motion", unsafeBitCast(thunk, to: GCallback.self), data,
                          { data, _ in Unmanaged<MotionHandler>.fromOpaque(data!).release() }, GConnectFlags(rawValue: 0))
}
#endif
