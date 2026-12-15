import Foundation

enum EnumValues {
    private static let labels: [String: String] = {
        guard let url = Bundle.resources.url(forResource: "TelemetryValues", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return table
    }()

    private static let fieldsByType = Schema.types.mapValues { definition in
        Dictionary((definition.fields ?? [:]).values.map { (SignalNames.normalize($0.key), $0.type) },
                   uniquingKeysWith: { firstValue, _ in firstValue })
    }

    static func field(_ key: String, of kind: String?) -> String? {
        guard let kind else { return nil }
        if kind.hasPrefix("Map<String,"), kind.hasSuffix(">") { return String(kind.dropFirst(11).dropLast()) }
        return fieldsByType[kind]?[SignalNames.normalize(key)]
    }

    static func item(of kind: String?) -> String? {
        guard let kind, kind.hasPrefix("List<"), kind.hasSuffix(">") else { return nil }
        return String(kind.dropFirst(5).dropLast())
    }

    static func isEnum(_ kind: String?) -> Bool {
        kind.flatMap { Schema.types[$0]?.values } != nil
    }

    static func code(_ value: JSONValue, kind: String?) -> String? {
        guard let kind, let values = Schema.types[kind]?.values else { return nil }
        if let n = value.integer { return values[Int(n)] }
        guard let text = value.text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if let n = Int(text) { return values[n] }
        if let code = values.values.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) { return code }
        return LevelColor.segments(for: kind).first {
            labels[$0.code]?.caseInsensitiveCompare(text) == .orderedSame
        }?.code
    }

    static func label(_ value: JSONValue, kind: String?) -> String? {
        if let code = code(value, kind: kind) { return labels[code].map(tr) ?? code }
        return nil
    }
}

extension SignalRow {
    private var attributeType: String? {
        EnumValues.field(key, of: "VehicleStatusUpdate")
    }

    // Read the type and value from the same field of the wrapper.
    var payload: (value: JSONValue, kind: String?)? {
        guard let value else { return nil }
        let vep = branch == "VEP"
        let message = vep ? "VehicleAttributeStatus" : (kind ?? attributeType)
        let valueType = EnumValues.field("value", of: message)
        guard let fields = value.object else { return (value, valueType) }
        let scalars = ["value", "bool_value", "string_value", "double_value", "int_value",
                       "boolValue", "stringValue", "doubleValue", "intValue"]
        for name in scalars {
            if let itemValue = fields[name] { return (itemValue, EnumValues.field(name, of: message) ?? valueType) }
        }
        if vep {
            if let itemValue = fields[key] { return (itemValue, EnumValues.field(key, of: message)) }
            // A dynamic attribute may have a specialized field alongside its timestamp, unit and status.
            let candidates = fields.keys.filter { name in
                let normalized = SignalNames.normalize(name)
                if normalized == "displayvalue" || normalized.hasSuffix("unit") { return false }
                if name.hasSuffix("_value") { return true }
                return EnumValues.field(name, of: message).flatMap { Schema.types[$0] } != nil
            }
            if candidates.count == 1, let name = candidates.first, let itemValue = fields[name] {
                return (itemValue, EnumValues.field(name, of: message))
            }
        }
        if !vep, fields.keys.contains(where: { EnumValues.field($0, of: valueType) != nil }) {
            return (value, valueType)
        }
        return (value, message)
    }

    var content: JSONValue? { payload?.value }

    var enumValue: (value: JSONValue, kind: String)? {
        guard let payload else { return nil }
        if branch == "VEP", let fields = value?.object,
           ["nil_value", "nilValue", "unsupported_value", "unsupportedValue"].contains(where: { fields[$0] != nil }) { return nil }
        if let kind = payload.kind, EnumValues.isEnum(kind) { return (payload.value, kind) }
        // VEP can name a status using either schema.
        // A bare index in int_value cannot identify the schema.
        guard branch == "VEP", payload.value != .null else { return nil }
        let types = [EnumValues.field(key, of: "VehicleAttributeStatus"),
                     EnumValues.field("value", of: attributeType)].compactMap { $0 }.filter { EnumValues.isEnum($0) }
        guard !types.isEmpty else { return nil }
        let names = [payload.value.text, reading?.displayValue].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        for name in names where Int(name) == nil {
            if let kind = types.first(where: { EnumValues.code(.string(name), kind: $0) != nil }) {
                return (.string(name), kind)
            }
        }
        return nil
    }
}
