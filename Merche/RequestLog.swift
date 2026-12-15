import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

struct ServiceCall: Identifiable {
    enum Operation: String {
        case browser = "Autorización en el navegador"
        case tokenExchange = "Canje de código"
        case refresh = "Renovación de token"
        case garage = "Vehículos"
        case updates = "Actualizaciones de software"
        case controls = "Disponibilidad de mandos"
        case consumption = "Consumo"
        case status = "Estado del vehículo"
        case exterior = "Vista exterior"
        case topView = "Vista cenital"
        case imageDownload = "Descarga de imagen"
        case channel = "Apertura del WebSocket"
    }

    let id = UUID()
    let time = Date()
    let operation: Operation
    var request: URLRequest
    var status: String? = "En curso"
    var httpCode: Int?
    var consumptionDetails: ConsumptionDetails?

    var displayPath: String {
        if operation == .updates { return "/v2/vehicle/{VIN o FIN}/softwareupdate" }
        if operation == .controls { return "/v1/vehicle/{VIN o FIN}/capabilities/commands" }
        if operation == .consumption { return "/v3/vehicle/{VIN o FIN}/consumption" }
        if operation == .status { return "/v1/vehicle/{VIN o FIN}/vehicleattributes" }
        if operation == .exterior {
            return request.url?.lastPathComponent == "images" ? "/v1/vehicle/{VIN o FIN}/images" : "/v2/vehicles/{VIN o FIN}/images/exterior"
        }
        if operation == .topView { return "/v2/vehicle/{VIN o FIN}/topviewimage" }
        if operation == .imageDownload { return request.url?.host ?? "" }
        return request.url?.path ?? ""
    }

    var curl: String {
        func quote(_ text: String) -> String {
            "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        guard let url = request.url else { return "" }
        var destination = url.absoluteString
        var req = request
        var command = "curl --disable --globoff"
        if operation == .channel {
            // The system curl supports HTTPS even when it lacks wss support.
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.scheme = "https"
            destination = components?.url?.absoluteString ?? destination
            command += " --http1.1 --max-time 5 --dump-header - --output /dev/null"
            let key = withUnsafeBytes(of: UUID().uuid) { Data($0).base64EncodedString() }
            for (name, value) in ["Connection": "Upgrade", "Upgrade": "websocket",
                                  "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": key]
                where req.value(forHTTPHeaderField: name) == nil {
                req.setValue(value, forHTTPHeaderField: name)
            }
        } else {
            command += " --include"
        }
        var parts = [command, "--request " + quote(req.httpMethod ?? "GET"), "--url " + quote(destination)]
        for (name, value) in (req.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            parts.append("--header " + quote(value.isEmpty ? name + ";" : name + ": " + value))
        }
        var prefix = ""
        if let bodyData = req.httpBody {
            if let text = String(data: bodyData, encoding: .utf8), !text.hasPrefix("@"), !text.contains("\0") {
                parts.append("--data-binary " + quote(text))
            } else {
                prefix = "printf '%s' " + quote(bodyData.base64EncodedString()) + " | /usr/bin/base64 -D | "
                parts.append("--data-binary @-")
            }
        }
        return prefix + parts.joined(separator: " \\\n  ")
    }
}

@MainActor
final class RequestLog: ObservableObject {
    @Published private(set) var calls: [ServiceCall] = []
    nonisolated init() {}

    func start(_ operation: ServiceCall.Operation, _ request: URLRequest) -> UUID {
        let call = ServiceCall(operation: operation, request: request)
        calls.append(call)
        return call.id
    }

    func update(_ id: UUID, _ status: String?, response: URLResponse? = nil, sent: URLRequest? = nil,
                consumptionDetails: ConsumptionDetails? = nil) {
        guard let i = calls.lastIndex(where: { $0.id == id }) else { return }
        var call = calls[i]
        for (name, value) in sent?.allHTTPHeaderFields ?? [:]
            where call.request.value(forHTTPHeaderField: name) == nil {
            call.request.setValue(value, forHTTPHeaderField: name)
        }
        if let http = response as? HTTPURLResponse { call.httpCode = http.statusCode }
        call.status = status
        call.consumptionDetails = consumptionDetails
        calls[i] = call
    }

    func http<T>(_ operation: ServiceCall.Operation, _ request: URLRequest, session: URLSession,
                 imageRequest: ((URL) -> URLRequest)? = nil,
                 transportFailure: () async -> Void = {},
                 successStatus: (T) -> String? = { _ in nil },
                 parse: (Data, URLResponse) async throws -> T) async throws -> T {
        let id = start(operation, request)
        let metrics = RequestMetrics(imageRequest: imageRequest)
        var response: URLResponse?
        var consumptionDetails: ConsumptionDetails?
        do {
            let (data, received) = try await session.data(for: request, delegate: metrics)
            response = received
            if operation == .consumption, let http = received as? HTTPURLResponse, http.statusCode == 412 {
                consumptionDetails = ConsumptionDetails(data: data, response: http, request: request)
            }
            let result = try await parse(data, received)
            update(id, successStatus(result), response: response, sent: metrics.sent)
            return result
        } catch {
            if response == nil { await transportFailure() }
            let detail: String?
            if case AppError.http(let code) = error, (response as? HTTPURLResponse)?.statusCode == code {
                detail = AppError.httpDetails(code)
            } else {
                detail = error.localizedDescription
            }
            update(id, detail, response: response, sent: metrics.sent,
                   consumptionDetails: consumptionDetails)
            throw error
        }
    }
}

final class RequestMetrics: RedirectBlocker, @unchecked Sendable {
    private let imageRequest: ((URL) -> URLRequest)?
    init(imageRequest: ((URL) -> URLRequest)? = nil) { self.imageRequest = imageRequest }

    override func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                             newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let imageRequest, let url = request.url, url.isHTTPSImage else { return completionHandler(nil) }
        completionHandler(imageRequest(url))
    }
    private let lock = NSLock()
    private var request: URLRequest?
    var sent: URLRequest? { lock.withLock { request } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock { request = metrics.transactionMetrics.last?.request }
    }
}

#if canImport(SwiftUI)
struct RequestHistory: View {
    @ObservedObject var log: RequestLog
    @Environment(\.dismiss) private var close

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Llamadas de red").font(.title2.bold())
                Spacer()
                Button("Cerrar") { close() }.keyboardShortcut(.cancelAction)
            }.padding()
            if log.calls.isEmpty {
                EmptyState(tr("Todavía no hay llamadas"))
            } else {
                List(log.calls.reversed()) { call in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tr(call.operation.rawValue)).fontWeight(.semibold)
                            Text(verbatim: [call.time.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: Language.current.locale)),
                                            call.httpCode.map { "HTTP \($0)" }, call.consumptionDetails == nil ? call.status.map(tr) : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                            if let detail = call.consumptionDetails {
                                Text(verbatim: detail.text)
                            }
                            Text(verbatim: (call.request.httpMethod ?? "GET") + " " +
                                 call.displayPath).font(.caption.monospaced())
                        }.textSelection(.enabled)
                        Spacer()
                        Button(call.consumptionDetails == nil ? tr("Copiar curl con credenciales") : tr("Copiar diagnóstico")) {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            let text = call.consumptionDetails.map { tr("Consumo · HTTP 412\n") + $0.text }
                            pasteboard.setString(text ?? call.curl, forType: .string)
                        }
                    }.padding(.vertical, 4)
                }
            }
        }.frame(minWidth: 660, minHeight: 360)
    }
}
#endif
