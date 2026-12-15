import Foundation

enum JSONValue: Codable, Equatable {
    case null, bool(Bool), int(Int64), decimal(Double), string(String), array([JSONValue]), map([String: JSONValue])
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int64.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .decimal(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .map(try c.decode([String: JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .decimal(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .map(let m): try c.encode(m)
        }
    }
    var object: [String: JSONValue]? { if case let .map(v) = self { return v }; return nil }
    var integer: Int64? { if case let .int(v) = self { return v }; return nil }
    var number: Double? {
        switch self { case .int(let i): Double(i); case .decimal(let d): d; default: nil }
    }
    var text: String? { if case let .string(v) = self { return v }; return nil }
    var trimmedText: String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
    var summary: String {
        switch self {
        case .null: tr("Sin valor")
        case .bool(let b): b ? tr("Sí") : tr("No")
        case .int(let i): String(i)
        case .decimal(let d): d.formatted(.number.locale(Language.current.locale).precision(.significantDigits(1...12)))
        case .string(let s): s
        case .array(let a): a.count == 1 ? tr("1 elemento") : tr("%@ elementos", a.count)
        case .map(let m):
            ["display_value", "value", "double_value", "int_value", "bool_value", "string_value"]
                .lazy.compactMap { m[$0] }.first?.summary ?? (m.count == 1 ? tr("1 campo") : tr("%@ campos", m.count))
        }
    }
    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? summary
    }
}

struct Definition: Decodable {
    struct Property: Decodable { let key: String; let type: String }
    let fields: [Int: Property]?
    let values: [Int: String]?
}
enum Schema {
    static let types: [String: Definition] = {
        guard let url = Bundle.resources.url(forResource: "Schema", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let types = try? JSONDecoder().decode([String: Definition].self, from: data) else {
            preconditionFailure("Missing telemetry schema")
        }
        return types
    }()
    static let catalog = Dictionary(uniqueKeysWithValues: (types["VehicleStatusUpdate"]?.fields ?? [:]).map { ($0.value.key, $0.value.type) })
}

extension Bundle {
    /// Merche's resources: the app bundle in Xcode builds, and SwiftPM's
    /// resource bundle in Package.swift builds, such as on Linux.
    static var resources: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        .main
        #endif
    }
}
