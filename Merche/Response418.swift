import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Response418 {
    let headers: String
    let bodyData: String

    static let concealed = "[oculto]"

    init(http: HTTPURLResponse, data: Data, identifiers: [String: String], credential: String?) {
        let lines = http.allHeaderFields.compactMap { key, value -> String? in
            guard let name = key as? String else { return nil }
            let text = String(describing: value)
            let id = identifiers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
            let parts = name.lowercased().components(separatedBy: "-")
            let label = id != nil || parts.allSatisfy(Self.headerParts.contains) ? name : Self.concealed
            return label + ": " + (id ?? Self.headerValue(name.lowercased(), text))
        }
        func redactCredential(_ text: String) -> String {
            guard let credential, !credential.isEmpty else { return text }
            return text.replacingOccurrences(of: credential, with: Self.concealed)
        }
        headers = redactCredential(lines.sorted().joined(separator: "\n"))
        bodyData = redactCredential(Self.sanitizedBody(data))
    }

    static func sanitizedID(_ value: String, credential: String?) -> String {
        if let credential, !credential.isEmpty, value.contains(credential) { return concealed }
        // Accept UUIDs, hexadecimal trace IDs and W3C traceparent values.
        let pattern = #"^(?:[a-fA-F0-9]{16}|[a-fA-F0-9]{32}|[a-fA-F0-9]{2}-[a-fA-F0-9]{32}-[a-fA-F0-9]{16}-[a-fA-F0-9]{2})$"#
        return UUID(uuidString: value) != nil || value.range(of: pattern, options: .regularExpression) != nil ? value : concealed
    }

    // Custom header names may also contain account data.
    private static let headerParts = Set("""
        accept access account age akamai allow amz amzn api auth authenticate authorization aws
        bearer cache cf charset cloudfront connection content control cookie correlation credentials
        cross date debug disposition edge encoding error etag expires expose forwarded for frame
        from headers host id key language last length limit location mb mercedes methods modified
        options origin policy pragma proxy range ray referer referrer remaining request reset
        retry after security server set site status strict timing token trace transfer transport
        type vary via www x xss protection hsts alt svc pop powered by ratelimit rate
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    private static func headerValue(_ name: String, _ value: String) -> String {
        switch name {
        case "content-type":
            let kind = value.components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces).lowercased()
            return ["application/json", "application/problem+json", "text/plain", "text/html",
                    "application/xml", "text/xml", "application/octet-stream"].contains(kind) ? kind : concealed
        case "content-length", "age", "retry-after":
            if let n = UInt64(value) { return String(n) }
        case "date", "last-modified", "expires":
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            if let date = formatter.date(from: value) { return formatter.string(from: date) }
        case "content-encoding", "transfer-encoding", "connection", "cache-control", "server":
            return sanitizedText(value)
        default: break
        }
        return concealed
    }

    // Error responses may contain free text, even inside a "message" field.
    // Keep known diagnostic terms without guessing the format of every secret.
    private static let vocabulary = Set("""
        418 a access access_denied akamai an and application argument as at authentication authorization
        bad be blocked br by cache cannot client cloudfront close code connection could credentials
        deflate denied detected does edge error failed failure forbidden for found from gateway gzip
        header headers http i i'm in incorrect invalid invalid_client invalid_grant invalid_request
        invalid_token is it keep-alive limit malformed me mercedes-benz method missing no no-cache
        no-store not of on or permission permissions please private proxy public reason refused rejected
        request requested required resource response restricted ris-application-version satisfied scope
        security server service signature status supported teapot temporary the this to token too
        unable unauthorized unauthorized_client unavailable unknown unsupported valid validation
        was with x-applicationname x-locale x-trackingid your nginx envoy chunked identity
        acceso cabecera cliente de denegado el en inválido la no petición rechazada solicitud
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    private static func sanitizedText(_ text: String) -> String {
        let signs = CharacterSet(charactersIn: ".,:;!?\"()")
        return text.split(whereSeparator: { $0.isWhitespace }).map { part in
            let word = String(part).trimmingCharacters(in: signs).lowercased()
            return vocabulary.contains(word) ? String(part) : concealed
        }.joined(separator: " ")
    }

    private static func sanitizedJSON(_ value: JSONValue) -> JSONValue {
        switch value {
        case .map(let fields):
            var output: [String: JSONValue] = [:]
            for (key, itemValue) in fields {
                switch key.lowercased() {
                case "error", "errors", "message", "detail", "description", "error_description",
                     "title", "status", "statuscode", "code", "errorcode", "reason", "type":
                    output[key] = sanitizedJSON(itemValue)
                case "access_token", "refresh_token", "id_token", "email", "vin", "account", "token":
                    output[key] = .string(concealed)
                default: output[concealed] = .string(concealed)
                }
            }
            return .map(output)
        case .array(let array): return .array(array.map(sanitizedJSON))
        case .string(let string): return .string(sanitizedText(string))
        case .int(418), .null: return value
        default: return .string(concealed)
        }
    }

    private static func sanitizedBody(_ data: Data) -> String {
        if data.isEmpty { return tr("Vacío") }
        guard data.count <= 64 * 1024 else { return tr("Contenido omitido (%@ bytes)", data.count) }
        if let json = try? JSONDecoder().decode(JSONValue.self, from: data) { return sanitizedJSON(json).json }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            return tr("Contenido binario (%@ bytes)", data.count)
        }
        let visible = text.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>|<[^>]*>"#,
                                                  with: " ", options: .regularExpression)
        let trimmed = sanitizedText(visible)
        return trimmed.isEmpty ? tr("Sin texto visible") : trimmed
    }
}
