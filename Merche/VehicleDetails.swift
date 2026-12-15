import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

extension Vehicle {
    static let enumerations = [
        "COMPANY": "Empresa", "PARTNER": "Socio", "USER": "Usuario", "BUILTIN": "Integrada",
        "NONE": "Sin conectividad", "ADAPTER": "Adaptador", "DEFAULT": "Estándar", "SCLASS": "Clase S",
        "SUPPORTED": "Compatible", "UNSUPPORTED": "Incompatible", "UNKNOWN": "Desconocido",
        "MANAGE_IN_HEAD_UNIT": "Gestión desde el vehículo", "SERVICE_NOT_ACTIVE": "Servicio inactivo",
        "SALES": "Ventas", "SERVICE": "Servicio"
    ]
}

/// One field of the vehicle details panel.
struct VehicleDetail: Identifiable {
    let id: [String]
    let title: String
    let value: String
}

extension Vehicle {
    private static let detailNames = [
        "vin": "VIN", "fin": "FIN", "carline": "Modelo", "licensePlate": "Matrícula",
        "salesRelatedInformation": "Configuración", "baumuster": "Variante de fábrica",
        "line": "Línea de acabado", "paint": "Pintura", "upholstery": "Tapicería",
        "vehicleSegment": "Segmento", "vehicleConnectivity": "Conectividad",
        "authorizationType": "Autorización", "isOwner": "Titular", "trustLevel": "Nivel de confianza",
        "accessibleUntil": "Acceso hasta", "isTemporarilyAccessible": "Acceso temporal",
        "canReceiveVAC": "Recepción de códigos VAC", "supportsHeadUnitApps": "Apps del sistema multimedia",
        "normalizedProfileControlSupport": "Control del perfil", "profileSyncSupport": "Sincronización del perfil",
        "role": "Función", "updatedAt": "Actualización", "userManual": "Manual de usuario",
        "pdfUrl": "PDF", "oomUrl": "Manual en línea", "indicatorImageUrl": "Imagen del vehículo",
        "brand": "Marca", "model": "Modelo", "modelId": "Código de modelo", "engineType": "Tipo de motor",
        "category": "Categoría", "platformType": "Platform", "name": "Nombre", "address": "Dirección",
        "city": "Municipio", "zipCode": "Código postal", "street": "Calle", "countryIsoCode": "País"
    ]
    private static func detailData(_ value: JSONValue, path: [String], title: String) -> [VehicleDetail] {
        if path.last?.localizedCaseInsensitiveContains("dealer") == true { return [] }
        switch value {
        case .map(let fields):
            let configuration = path.first == "salesRelatedInformation" && path.count == 2
            let keys = path.last == "baumuster" ? ["baumusterDescription", "baumuster"] : ["description", "code"]
            let parts = configuration ? keys.compactMap { fields[$0]?.trimmedText } : []
            var rows: [VehicleDetail] = parts.isEmpty ? [] : [VehicleDetail(id: path, title: title, value: parts.joined(separator: " · "))]
            for key in fields.keys.sorted() where parts.isEmpty || !keys.contains(key) {
                let label = detailNames[key].map(tr) ?? key
                let prefix = path.isEmpty || path == ["salesRelatedInformation"] ? "" : title + " · "
                rows += detailData(fields[key]!, path: path + [key], title: prefix + label)
            }
            return rows
        case .array(let array):
            return array.enumerated().flatMap { i, item in
                detailData(item, path: path + [String(i)], title: array.count == 1 ? title : "\(title) \(i + 1)")
            }
        case .null: return []
        default:
            let text = value.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            let isEnum = ["authorizationType", "vehicleConnectivity", "vehicleSegment", "normalizedProfileControlSupport",
                          "profileSyncSupport", "role"].contains(path.last ?? "")
            return [VehicleDetail(id: path, title: title, value: isEnum ? (Vehicle.enumerations[text].map(tr) ?? text) : text)]
        }
    }

    /// The vehicle's fields as labelled rows, starting with the most useful ones.
    var details: [VehicleDetail] {
        let priorityKeys = ["carline", "licensePlate", "vin", "fin", "salesRelatedInformation", "vehicleSegment", "vehicleConnectivity"]
        let keys = priorityKeys + fields.keys.filter { !priorityKeys.contains($0) }.sorted()
        return keys.flatMap { key -> [VehicleDetail] in
            guard let value = fields[key] else { return [] }
            return Self.detailData(value, path: [key], title: Self.detailNames[key].map(tr) ?? key)
        }
    }
}

#if canImport(SwiftUI)
struct VehicleDetailsButton: View {
    let vehicle: Vehicle
    @State private var isPresented = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            Label("Ficha del vehículo", systemImage: "info.circle")
                .labelStyle(.iconOnly).font(.system(size: 17))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(tr("Ver ficha del vehículo"))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VehicleDetails(vehicle: vehicle)
        }
    }
}

private struct VehicleDetails: View {
    let vehicle: Vehicle
    @Environment(\.dismiss) private var close

    var body: some View {
        let rows = vehicle.details
        VStack(spacing: 0) {
            HStack {
                Text("Ficha del vehículo").font(.title3.bold())
                Spacer()
                Button { close() } label: {
                    Label("Cerrar", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                        .font(.system(size: 17)).foregroundStyle(.secondary)
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).help(tr("Cerrar"))
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 20, alignment: .topLeading)],
                          alignment: .leading, spacing: 14) {
                    ForEach(rows) { row in
                        if let url = URL(string: row.value), url.isHTTPSImage {
                            Link(destination: url) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(verbatim: row.title).multilineTextAlignment(.leading)
                                    Image(systemName: "arrow.up.right.square").accessibilityHidden(true)
                                }
                            }
                            .help(tr("Abrir en el navegador · ") + (url.host ?? ""))
                        } else {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title).font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: row.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }.padding(18)
            }
            .frame(maxHeight: 380)
        }
        .frame(width: 510)
        .privacySensitive()
    }
}
#endif
