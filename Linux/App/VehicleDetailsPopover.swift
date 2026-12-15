#if os(Linux)
import CAdwaita
import Foundation

/// The info button beside the model name and its "Ficha del vehículo" popover,
/// like VehicleDetailsButton in Merche/VehicleDetails.swift.
@MainActor
enum VehicleDetailsPopover {
    static func button(_ vehicle: Vehicle) -> Widget {
        let button = gtk_menu_button_new()!
        gtk_menu_button_set_icon_name(cast(button), "help-about-symbolic")
        gtk_widget_set_tooltip_text(button, tr("Ver ficha del vehículo"))
        gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
        UI.style(button, ["flat", "circular"])
        let popover = gtk_popover_new()!
        gtk_popover_set_child(cast(popover), content(vehicle))
        gtk_menu_button_set_popover(cast(button), popover)
        return button
    }

    private static func content(_ vehicle: Vehicle) -> Widget {
        let box = UI.vbox(spacing: 0)
        gtk_widget_set_size_request(box, 510, -1)
        let title = UI.label(tr("Ficha del vehículo"), ["title-3"], wrap: false)
        UI.margins(title, 14)
        let flow = gtk_flow_box_new()!
        gtk_flow_box_set_selection_mode(cast(flow), GTK_SELECTION_NONE)
        gtk_flow_box_set_min_children_per_line(cast(flow), 2)
        gtk_flow_box_set_max_children_per_line(cast(flow), 2)
        gtk_flow_box_set_column_spacing(cast(flow), 20)
        gtk_flow_box_set_row_spacing(cast(flow), 14)
        gtk_flow_box_set_homogeneous(cast(flow), 1)
        UI.margins(flow, 18)
        for row in vehicle.details {
            let item: Widget
            if let url = URL(string: row.value), url.isHTTPSImage {
                item = gtk_link_button_new_with_label(url.absoluteString, row.title)!
                gtk_widget_set_tooltip_text(item, tr("Abrir en el navegador · ") + (url.host ?? ""))
                gtk_widget_set_halign(item, GTK_ALIGN_START)
            } else {
                item = UI.vbox(spacing: 3)
                UI.append(item, UI.label(row.title, ["caption", "dim-label"]), UI.label(row.value, [], selectable: true))
            }
            gtk_flow_box_append(cast(flow), item)
        }
        let scroll = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(cast(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_max_content_height(cast(scroll), 380)
        gtk_scrolled_window_set_propagate_natural_height(cast(scroll), 1)
        gtk_scrolled_window_set_child(cast(scroll), flow)
        UI.append(box, title, gtk_separator_new(GTK_ORIENTATION_HORIZONTAL), scroll)
        return box
    }
}
#endif
