import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ConsumptionDetails {
    let code: String?
    let message: String?

    init(data: Data, response: HTTPURLResponse, request: URLRequest) {
        var fields: [String: JSONValue] = [:]
        var text: String?
        var secrets = Set<String>()
        if data.count <= 64 * 1024 {
            if let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
                fields = json.object ?? [:]
                if let error = fields["error"]?.object {
                    fields.merge(error) { _, specific in specific }
                } else if case .array(let errors) = fields["errors"], let firstValue = errors.first?.object {
                    fields.merge(firstValue) { _, specific in specific }
                }
                Self.collectSecrets(json, in: &secrets)
                text = json.text
            } else if response.mimeType == "text/plain", let flat = String(data: data, encoding: .utf8),
                      let initial = flat.trimmingCharacters(in: .whitespacesAndNewlines).first,
                      !"<{[".contains(initial), !flat.contains("\0") {
                text = flat
            }
        }

        func field(_ names: [String]) -> String? {
            for name in names {
                guard let value = fields[name] else { continue }
                if let string = value.text, !string.isEmpty { return string }
                if let integer = value.integer { return String(integer) }
            }
            return nil
        }

        let token = request.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) }
        let vehicle = request.url?.deletingLastPathComponent().lastPathComponent
        for value in [token, vehicle].compactMap({ $0 }) where !value.isEmpty { secrets.insert(value) }
        func clear(_ value: String?) -> String? {
            guard var result = value else { return nil }
            for secret in secrets.sorted(by: { $0.count > $1.count }) {
                result = result.replacingOccurrences(of: secret, with: "[oculto]", options: [.literal, .caseInsensitive])
            }
            // A message may include another credential or refer to a different vehicle.
            let patterns = [
                #"(?i)\bBearer\s+["']?[^\s,;"']+["']?"#,
                #"(?i)\b(?:access[_-]?token|refresh[_-]?token|id[_-]?token|token|vin|fin)\b["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,;&]+)"#,
                #"\beyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*"#,
                #"(?i)(?<![a-z0-9])[a-hj-npr-z0-9]{17}(?![a-z0-9])"#
            ]
            for pattern in patterns {
                result = result.replacingOccurrences(of: pattern, with: "[oculto]", options: .regularExpression)
            }
            let line = result.components(separatedBy: .controlCharacters).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return nil }
            return line.count > 512 ? String(line.prefix(512)) + "…" : line
        }
        code = clear(field(["errorCode", "error_code", "code", "error", "statusCode"]))
        message = clear(field(["message", "errorMessage", "error_message", "detail", "error_description",
                               "errorDescription", "description", "reason", "title"]) ?? text)
    }

    private static func collectSecrets(_ value: JSONValue, in secrets: inout Set<String>) {
        switch value {
        case .map(let fields):
            for (key, itemValue) in fields {
                let name = key.lowercased().filter { $0.isLetter }
                if (name.hasSuffix("token") || ["vin", "fin", "finorvin"].contains(name)),
                   let text = itemValue.text, !text.isEmpty {
                    secrets.insert(text)
                }
                collectSecrets(itemValue, in: &secrets)
            }
        case .array(let values):
            for itemValue in values { collectSecrets(itemValue, in: &secrets) }
        default: break
        }
    }

    var text: String {
        let parts = [code.map { tr("Código %@", $0) }, message].compactMap { $0 }
        return parts.isEmpty ? tr("Sin detalle de Mercedes") : parts.joined(separator: " · ")
    }
}
