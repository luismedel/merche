import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum ECERegion {
    static let bff = "https://bff.emea-prod.mobilesdk.mercedes-benz.com"
    static let attributes = "https://widget.emea-prod.mobilesdk.mercedes-benz.com"
    static let events = "wss://websocket.emea-prod.mobilesdk.mercedes-benz.com/v2/ws"
}

// Attribute polling runs independently of WebSocket keepalives and reconnection.
enum MercedesTiming {
    static let start: Duration = .seconds(1)
    static let attributes: Duration = .seconds(15 * 60)
    static let ping: Duration = .seconds(6)
    static let retries = 5

    static func reconnectDelay(_ error: Error, attempts: Int) -> Duration? {
        guard attempts < retries, !(error is CancellationError), !(error is IdentityError) else { return nil }
        if let problem = error as? AppError {
            guard case .http(let status) = problem, (500...599).contains(status) else { return nil }
        }
        return .seconds(5)
    }
}

struct Connection {
    let base: URL
    let consumption: URL
    let attributes: URL?
    let events: URL?
    let access: () async throws -> String
    let refreshAfterRejection: ((String) async throws -> String)?
    let sessionID: UUID
    let country: String
    let preferences: UserDefaults?
    let sessionData: (() async -> SessionData)?

    init(base: String, consumption: String, events: String?, token: String, country: String) throws {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { throw AppError.address }
        try self.init(base: base, consumption: consumption, events: events, country: country, sessionID: UUID(), access: { value })
    }

    init(base: String, consumption: String, events: String?, country: String, sessionID: UUID, preferences: UserDefaults? = nil,
         attributes: String? = nil, sessionData: (() async -> SessionData)? = nil,
         refreshAfterRejection: ((String) async throws -> String)? = nil, access: @escaping () async throws -> String) throws {
        func address(_ text: String, scheme: String) throws -> URL {
            guard let url = URL(string: text), url.scheme?.lowercased() == scheme, let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.fragment == nil, url.query == nil else { throw AppError.address }
            return url
        }
        self.base = try address(base, scheme: "https")
        self.consumption = try address(consumption.isEmpty ? base : consumption, scheme: "https")
        self.attributes = try attributes.map { try address($0, scheme: "https") }
        self.events = try events.map { try address($0, scheme: "wss") }
        self.access = access
        self.refreshAfterRejection = refreshAfterRejection
        self.sessionID = sessionID
        self.preferences = preferences
        self.sessionData = sessionData
        self.country = country.uppercased()
        guard self.country.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil else { throw AppError.address }
    }
}

class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GarageDiagnostics {
    let time: Date
    let trackingID: String
    let httpStatus: Int?
    let identifiers: [String: String]
    let details418: Response418?

    init(time: Date, trackingID: String, response: HTTPURLResponse?, data: Data, credential: String?) {
        self.time = time
        self.trackingID = trackingID
        httpStatus = response?.statusCode
        let headers = ["X-Request-ID", "X-RequestId", "Request-ID", "X-Correlation-ID", "X-CorrelationId",
                       "X-TrackingId", "X-Tracking-ID", "Traceparent", "X-Amzn-RequestId", "X-Amz-Cf-Id"]
        var ids: [String: String] = [:]
        for name in headers {
            if let value = response?.value(forHTTPHeaderField: name), !value.isEmpty {
                ids[name] = response?.statusCode == 418 ? Response418.sanitizedID(value, credential: credential) : value
            }
        }
        identifiers = ids
        if let response, response.statusCode == 418 {
            details418 = Response418(http: response, data: data, identifiers: ids, credential: credential)
        } else {
            details418 = nil
        }
    }
}

final class MercedesService {
    private let config: Connection
    private let session: URLSession
    private let log: RequestLog
    private let locale: Locale
    let imageCache: ImageCache

    init(_ config: Connection, session: URLSession? = nil, log: RequestLog = RequestLog(),
         imageDirectory: URL = ImageCache.standard.directory, locale: Locale = Language.systemLocale) {
        imageCache = ImageCache(directory: imageDirectory)
        self.locale = locale
        self.log = log
        self.config = config
        self.session = session ?? Self.privateSession()
    }

    static func privateSession() -> URLSession {
        let options = URLSessionConfiguration.ephemeral
        options.timeoutIntervalForRequest = 20
        options.httpShouldSetCookies = false
        options.urlCache = nil
        return URLSession(configuration: options, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    private func withRefresh<T>(_ request: URLRequest, send: (URLRequest) async throws -> T) async throws -> T {
        do {
            return try await send(request)
        } catch AppError.http(401) {
            guard let renew = config.refreshAfterRejection, let auth = request.value(forHTTPHeaderField: "Authorization")
            else { throw AppError.http(401) }
            try Task.checkCancellation()
            let prefix = request.url?.scheme?.lowercased() == "wss" ? "" : "Bearer "
            let token = try await renew(String(auth.dropFirst(prefix.count)))
            try Task.checkCancellation()
            var retry = request
            retry.setValue(prefix + token, forHTTPHeaderField: "Authorization")
            retry.setValue(UUID().uuidString, forHTTPHeaderField: "X-TrackingId")
            return try await send(retry)
        }
    }

    private func fetch<T: Decodable>(_ operation: ServiceCall.Operation, _ request: URLRequest,
                                     validate: (T) -> Bool = { _ in true },
                                     onResponse: (URLRequest, HTTPURLResponse?, Data) async -> Void = { _, _, _ in }) async throws -> T {
        var req = request
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await withRefresh(req) { sent in
            try await log.http(operation, sent, session: session, transportFailure: { await onResponse(sent, nil, Data()) }) { data, response in
                let http = response as? HTTPURLResponse
                await onResponse(sent, http, data)
                guard let http else { throw AppError.formatError }
                guard (200...299).contains(http.statusCode) else { throw AppError.http(http.statusCode) }
                guard let object = try? JSONDecoder().decode(T.self, from: data), validate(object) else { throw AppError.formatError }
                return object
            }
        }
    }

    // Use the language tag's region for X-Locale even when macOS overrides
    // the region for formatting (e.g. en-US-u-rg-eszzzz).
    private var networkLocale: String {
        let language = locale.language
        let code = language.languageCode?.identifier ?? "es"
        let country = language.region?.identifier ?? config.country
        return "\(code)-\(country)"
    }

    func serviceRequest(_ url: URL, trackingID: String = UUID().uuidString) async throws -> URLRequest {
        try Task.checkCancellation()
        let token = try await config.access()
        try Task.checkCancellation()
        let app = config.preferences.map(AppIdentifiers.read) ?? AppIdentifiers()
        var req = URLRequest(url: url, sessionID: config.sessionID, identifiers: app)
        if url.scheme?.lowercased() == "wss" {
            req.setValue(token, forHTTPHeaderField: "Authorization")
            req.setValue(config.sessionID.uuidString, forHTTPHeaderField: "APP-SESSION-ID")
            req.setValue("PROTO", forHTTPHeaderField: "OUTPUT-FORMAT")
        } else {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }

        req.setValue(app.name, forHTTPHeaderField: "X-ApplicationName")
        req.setValue(app.version, forHTTPHeaderField: "ris-application-version")
        req.setValue(networkLocale, forHTTPHeaderField: "X-Locale")
        req.setValue(trackingID, forHTTPHeaderField: "X-TrackingId")

        return req
    }

    func garage(onQuery: @MainActor (GarageDiagnostics) -> Void = { _ in }) async throws -> Garage {
        let trackingID = UUID().uuidString
        let req = try await serviceRequest(config.base.appending(path: "v2/vehicles"), trackingID: trackingID)
        let time = Date()
        return try await fetch(.garage, req, validate: { $0.assignedVehicles != nil || $0.fleets != nil }) { sent, response, data in
            let credential = sent.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) }
            let diagnostics = GarageDiagnostics(time: time, trackingID: sent.value(forHTTPHeaderField: "X-TrackingId") ?? trackingID, response: response,
                                                data: data, credential: credential)
            await onQuery(diagnostics)
        }
    }

    // Profile queries keep personal data out of logs and curl commands.
    // They share this account's access and refresh handling, including concurrent 401 responses.
    func fetchAccountSection(_ resource: AccountResource, subject: String?) async throws -> AccountSection? {
        guard resource != .openID || subject != nil else { return nil }
        let url = resource.address(base: config.base)
        var req = try await serviceRequest(url)
        // Let ImageIO validate the photo regardless of its MIME type.
        if resource != .photo { req.setValue("application/json", forHTTPHeaderField: "Accept") }
        if resource == .agreements, req.value(forHTTPHeaderField: "X-ApplicationName") == AppIdentifiers.eceName {
            // LDSSO documents use a separate version from ris-application-version.
            req.setValue("2004", forHTTPHeaderField: "ldsso-appId")
            req.setValue("2004_128", forHTTPHeaderField: "ldsso-appVersion")
        }
        req.cachePolicy = .reloadIgnoringLocalCacheData
        var (data, http) = try await withRefresh(req, send: accountResponse)
        if resource == .photo, http.statusCode == 302 {
            // Download the signed URL once. A rejection by the image store must never
            // trigger a Mercedes me session refresh.
            let download = try Self.signedPhotoRequest(http.value(forHTTPHeaderField: "Location"))
            (data, http) = try await accountResponse(download)
        }
        if http.statusCode == 204 || (resource == .photo && http.statusCode == 404) { return nil }
        if resource == .agreements, http.statusCode == 400, data.count <= 64 * 1024,
           String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("ldsso") {
            return try await agreementsWithoutLDSSO()
        }
        guard http.statusCode == 200 || (resource == .agreements && http.statusCode == 206)
        else { throw AppError.http(http.statusCode) }
        return try resource.parse(data, subject: subject, partial: http.statusCode == 206)
    }

    // An LDSSO rejection invalidates the combined query. The service also
    // supports fetching each remaining group separately.
    private func agreementsWithoutLDSSO() async throws -> AccountSection {
        var rows: [AccountAgreement] = []
        for group in ["CODO", "CUSTOM", "ONEDOC", "TOAS", "NATCON"] {
            do {
                let url = AccountResource.agreementsURL(base: config.base, group: group)
                var req = try await serviceRequest(url)
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, http) = try await withRefresh(req, send: accountResponse)
                switch http.statusCode {
                case 200, 206:
                    guard let fields = try? AccountResource.readFields(data), let documents = fields[group] else { continue }
                    rows += AccountProfile.agreements([group: documents])
                case 204, 400, 404: continue
                default: throw AppError.http(http.statusCode)
                }
            } catch {
                try Task.checkCancellation()
                guard !rows.isEmpty, !(error is CancellationError) else { throw error }
                break
            }
        }
        guard !rows.isEmpty else { throw AppError.http(400) }
        return .agreements(rows, partial: true)
    }

    private func accountResponse(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request, delegate: RedirectBlocker())
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw AppError.formatError }
        if http.statusCode == 401 { throw AppError.http(401) }
        return (data, http)
    }

    static func signedPhotoRequest(_ location: String?) throws -> URLRequest {
        guard let location, let url = URL(string: location, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
              url.user == nil, url.password == nil, url.fragment == nil,
              let host = url.host?.lowercased(),
              host.range(of: #"^[a-z0-9]+\.blob\.core\.windows\.net$"#, options: .regularExpression) != nil,
              let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              parameters.contains(where: { $0.name == "sig" && $0.value?.isEmpty == false }),
              parameters.contains(where: { $0.name == "se" && $0.value?.isEmpty == false })
        else { throw AppError.formatError }

        // Preserve the signature and omit all account headers.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        return request
    }

    func commandCapabilities(_ id: String) async throws -> CommandCapabilities {
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw AppError.identifier }
        let url = config.base.appending(path: "v1/vehicle/\(id)/capabilities/commands")
        return try await fetch(.controls, serviceRequest(url))
    }

    func updates(_ id: String) async throws -> VehicleUpdates {
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw AppError.identifier }
        let url = config.consumption.appending(path: "v2/vehicle/\(id)/softwareupdate")
        return try await fetch(.updates, serviceRequest(url))
    }

    func consumption(_ id: String) async throws -> Consumption {
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw AppError.identifier }
        let url = config.consumption.appending(path: "v3/vehicle/\(id)/consumption")
            .appending(queryItems: [URLQueryItem(name: "countryCode", value: config.country)])
        let req = try await serviceRequest(url)
        return try await fetch(.consumption, req)
    }

    var allowsStatusQuery: Bool { config.attributes != nil }

    func initialState(_ vehicle: Vehicle) async throws -> StatusChange? {
        guard let base = config.attributes else { throw AppError.address }
        let id = vehicle.id
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw AppError.identifier }
        let url = base.appending(path: "v1/vehicle/\(id)/vehicleattributes")
        let req = try await serviceRequest(url)
        return try await withRefresh(req) { sent in
            try await log.http(.status, sent, session: session, successStatus: { (change: StatusChange?) in
                change.map { $0.readings.count == 1 ? tr("1 atributo") : tr("%@ atributos", $0.readings.count) } ?? tr("Sin atributos")
            }) { data, response in
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, http.url == url else { throw AppError.formatError }
                if http.statusCode == 204 { return nil }
                guard http.statusCode == 200 else { throw AppError.http(http.statusCode) }
                return try StatusChange.readQuery(data, for: vehicle)
            }
        }
    }

    private func loadPhoto(_ url: URL, reference: ImageReference, fallback: Bool,
                           vehicle: String, view: VehicleViewpoint) async throws -> VehiclePhoto {
        let file = imageCache.file(base: view == .topView ? config.consumption : config.base,
                                   vehicle: vehicle, view: view, reference: reference,
                                   url: url, fallback: fallback)
        let version = reference.eTag.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        var cachedEntry: ImageCache.Entry?
        var localPhoto: VehiclePhoto?
        if let entry = ImageCache.Entry.read(file),
           entry.catalogVersion == version,
           let photo = try? VehiclePhoto(id: url, view: view, download: entry.original) {
            localPhoto = photo
            // Older entries contain just the car. A full download restores the layers.
            if view != .topView || entry.preservesTopViewComponents == true {
                if version != nil { return photo }
                cachedEntry = entry
            }
        }
        // Send the CDN only validators for its own URL, including on redirects.
        let request = { [cachedEntry] (destination: URL) in cachedEntry?.request(destination) ?? URLRequest(url: destination) }
        do {
            return try await log.http(.imageDownload, request(url), session: session, imageRequest: request) { data, response in
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, let destination = http.url else { throw AppError.formatError }
                let label = http.value(forHTTPHeaderField: "ETag")
                let modification = http.value(forHTTPHeaderField: "Last-Modified")
                if http.statusCode == 304, var entry = cachedEntry, let localPhoto,
                   entry.httpDestination == ImageCache.digest(destination.absoluteString),
                   entry.eTagHTTP != nil || entry.lastModified != nil {
                    entry.eTagHTTP = label ?? entry.eTagHTTP
                    entry.lastModified = modification ?? entry.lastModified
                    entry.save(file, response: http)
                    return localPhoto
                }
                guard http.statusCode == 200 else { throw AppError.http(http.statusCode) }
                let photo = try VehiclePhoto(id: url, view: view, download: data)
                ImageCache.Entry(original: data, catalogVersion: version,
                                 httpDestination: ImageCache.digest(destination.absoluteString),
                                 eTagHTTP: label, lastModified: modification,
                                 preservesTopViewComponents: view == .topView ? true : nil).save(file, response: http)
                return photo
            }
        } catch {
            if !Task.isCancelled, view == .topView, cachedEntry == nil, version != nil, let localPhoto { return localPhoto }
            throw error
        }
    }

    private func exteriorCatalog(_ id: String, keys: [String]) async throws -> [ImageReference] {
        let catalog = config.base.appending(path: "v1/vehicle/\(id)/images").appending(queryItems: [
            URLQueryItem(name: "imageKeys", value: keys.joined(separator: ",")),
            URLQueryItem(name: "fallbackImage", value: "false")
        ])
        return try await fetch(.exterior, serviceRequest(catalog))
    }

    func showroomViews(for id: String, preferredAngle: Int?,
                       onReceive: @MainActor ([ShowroomView]) throws -> Void) async throws -> [ShowroomView] {
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw AppError.identifier }
        // Show the last view at launch while checking the catalog version.
        let saved = imageCache.cachedView(base: config.base, vehicle: id, degrees: preferredAngle ?? ShowroomView.coverAngle)
        if let saved { try await onReceive([saved]) }
        let keys = ShowroomView.angles.map { ShowroomView.key($0) }
        let references = try await exteriorCatalog(id, keys: keys)
        let byKey = Dictionary(grouping: references, by: \.imageKey)
        var views: [ShowroomView] = []
        var images = Set<URL>()
        var originals = Set<Data>()
        // Show the selected photo first and enable dragging as soon as adjacent frames arrive.
        let start = preferredAngle ?? ShowroomView.coverAngle
        let order = ShowroomView.angles.sorted { ShowroomView.distance($0, start) < ShowroomView.distance($1, start) }
        for degree in order {
            let key = ShowroomView.key(degree)
            candidates: for ref in byKey[key] ?? [] {
                for (index, link) in [ref.url, ref.alternativeUrl].enumerated() {
                    try Task.checkCancellation()
                    guard let link, let url = URL(string: link), url.isHTTPSImage, !images.contains(url),
                          let photo = try? await loadPhoto(url, reference: ref, fallback: index == 1, vehicle: id, view: .exterior),
                          !photo.hasTransparency else { continue }
                    images.insert(url)
                    guard originals.insert(photo.original).inserted else { continue }
                    views.append(ShowroomView(degrees: degree, photo: photo))
                    try await onReceive(views)
                    break candidates
                }
            }
            // Keep the selected angle even if its link is missing or the download fails.
            if let saved, saved.degrees == degree, views.isEmpty {
                views.append(saved)
                originals.insert(saved.photo.original)
            }
        }
        try Task.checkCancellation()
        return views.sorted { $0.degrees < $1.degrees }
    }

    func image(_ view: VehicleViewpoint, for id: String) async throws -> VehiclePhoto? {
        guard id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw AppError.identifier }
        var attempted = Set<URL>()
        func firstAvailable(_ references: [ImageReference]) async throws -> VehiclePhoto? {
            for ref in references {
                for (index, link) in [ref.url, ref.alternativeUrl].enumerated() {
                    try Task.checkCancellation()
                    guard let link, let url = URL(string: link), url.isHTTPSImage, attempted.insert(url).inserted else { continue }
                    if let photo = try? await loadPhoto(url, reference: ref, fallback: index == 1, vehicle: id, view: view) {
                        return photo
                    }
                }
            }
            return nil
        }

        if view == .topView {
            let url = config.consumption.appending(path: "v2/vehicle/\(id)/topviewimage")
            let reference: ImageReference = try await fetch(.topView, serviceRequest(url))
            return try await firstAvailable([reference])
        }

        // Fallbacks for vehicles without a showroom image series.
        for formats in [["A27", "A40", "P27"], ["P39", "A41", "A30", "P50", "A50", "A34", "A24", "P38"]] {
            let keys = ShowroomView.coverAngles.flatMap { degree in
                formats.map { ShowroomView.key(degree, imageFormat: $0) }
            }
            let references: [ImageReference]
            do {
                references = try await exteriorCatalog(id, keys: keys)
            } catch AppError.http(let status) where [400, 404].contains(status) {
                continue
            } catch AppError.http(let status) where [403, 405, 410, 500, 502, 503, 504].contains(status) {
                break
            }
            let byKey = Dictionary(grouping: references, by: \.imageKey)
            let sortedItems = keys.flatMap { byKey[$0] ?? [] } + (byKey[nil] ?? [])
            if let photo = try await firstAvailable(sortedItems) { return photo }
        }

        let angles = ShowroomView.coverAngles.map { URLQueryItem(name: "degrees", value: String($0)) }
        let byAngle = config.base.appending(path: "v2/vehicles/\(id)/images/exterior")
            .appending(queryItems: angles + [URLQueryItem(name: "fallbackImage", value: "false")])
        let references: [ImageReference] = try await fetch(.exterior, serviceRequest(byAngle))
        return try await firstAvailable(references)
    }

    func listen(channel: @escaping @MainActor (VehicleControls.Submission?) -> Void,
                pendingItems: @escaping @MainActor () -> Data,
                result: @escaping @MainActor (CommandResult) -> Void,
                receive: @escaping @MainActor (StatusEvent) -> Void) async throws {
        guard let url = config.events else { return }
        let req = try await serviceRequest(url)
        try await withRefresh(req) { try await listen($0, channel: channel, pendingItems: pendingItems, result: result, receive: receive) }
    }

    /// Delivers one binary frame from the channel and sends its acknowledgements.
    private func handle(_ data: Data, send: (Data) async throws -> Void,
                        pendingItems: @escaping @MainActor () -> Data,
                        result: @escaping @MainActor (CommandResult) -> Void,
                        receive: @escaping @MainActor (StatusEvent) -> Void) async throws {
        let frameData = try GarageFrame(data)
        for event in frameData.events {
            await receive(event)
            try Task.checkCancellation()
            if let acknowledgment = event.acknowledgment { try await send(acknowledgment) }
        }
        if frameData.requestsPending { try await send(pendingItems()) }
        for batch in frameData.commands {
            for order in batch.results { await result(order) }
            if let sequence = batch.sequence {
                let acknowledgment = CommandProtobuf.block(19, CommandProtobuf.integer(1, sequence))
                try await send(acknowledgment)
            }
        }
    }

    #if os(Linux)
    // Foundation's WebSocket task needs libcurl's WebSocket support, which Ubuntu 24.04
    // leaves out, so Linux uses libsoup. See Linux/Shims/SoupChannel.swift.
    private func listen(_ req: URLRequest, channel: @escaping @MainActor (VehicleControls.Submission?) -> Void,
                        pendingItems: @escaping @MainActor () -> Data,
                        result: @escaping @MainActor (CommandResult) -> Void,
                        receive: @escaping @MainActor (StatusEvent) -> Void) async throws {
        let ping = ChannelTiming.ping
        let socket = SoupChannel(request: req, maximumMessageSize: 4 * 1024 * 1024, pingInterval: ping)
        let id = await log.start(.channel, req)
        var heartbeat: Task<Void, Never>?
        defer {
            heartbeat?.cancel()
            socket.close()
        }
        do {
            try await withTaskCancellationHandler {
                try await socket.open(timeout: ChannelTiming.handshake)
                // Once open, close the channel if pings go unanswered for two intervals.
                // libsoup sends the first ping one interval after the handshake.
                heartbeat = Task {
                    var answered = socket.pongs
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: ping * 2) } catch { return }
                        let now = socket.pongs
                        if now == answered { return socket.close(failure: URLError(.timedOut)) }
                        answered = now
                    }
                }
                await log.update(id, tr("Canal abierto"), response: socket.response, sent: req)
                await channel { data in try await socket.send(data) }
                while !Task.isCancelled {
                    let data = try await socket.receive()
                    try await handle(data, send: socket.send, pendingItems: pendingItems, result: result, receive: receive)
                }
            } onCancel: { socket.close() }
            await channel(nil)
            await log.update(id, tr("Canal cerrado"), response: socket.response)
        } catch {
            await channel(nil)
            await log.update(id, Task.isCancelled ? tr("Canal cerrado") : error.localizedDescription,
                             response: socket.response, sent: req)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }
    #else
    private func listen(_ req: URLRequest, channel: @escaping @MainActor (VehicleControls.Submission?) -> Void,
                        pendingItems: @escaping @MainActor () -> Data,
                        result: @escaping @MainActor (CommandResult) -> Void,
                        receive: @escaping @MainActor (StatusEvent) -> Void) async throws {
        let socket = session.webSocketTask(with: req)
        socket.maximumMessageSize = 4 * 1024 * 1024
        let id = await log.start(.channel, req)
        let delegate = ChannelHandshake(log: log, id: id) { [weak socket] in
            guard let socket, socket.state == .running else { return }
            channel { data in try await socket.send(.data(data)) }
        }
        socket.delegate = delegate
        socket.resume()
        // Assign the delegate before resume(). URLSession releases it when the task finishes.
        defer { socket.cancel(with: .goingAway, reason: nil) }
        do {
            try await withTaskCancellationHandler {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    if case .data(let data) = message {
                        try await handle(data, send: { try await socket.send(.data($0)) },
                                         pendingItems: pendingItems, result: result, receive: receive)
                    }
                }
            } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
            await delegate.close()
            await channel(nil)
            await log.update(id, tr("Canal cerrado"), response: socket.response)
        } catch {
            await delegate.close()
            await channel(nil)
            await log.update(id, Task.isCancelled ? tr("Canal cerrado") : error.localizedDescription,
                             response: socket.response, sent: socket.currentRequest)
            if let http = socket.response as? HTTPURLResponse, (400...599).contains(http.statusCode) {
                throw AppError.http(http.statusCode)
            }
            throw error
        }
    }
    #endif
    func close() { session.invalidateAndCancel() }
}

#if !os(Linux)
private final class ChannelHandshake: RedirectBlocker, URLSessionWebSocketDelegate, @unchecked Sendable {
    let log: RequestLog
    let id: UUID
    let isOpen: @MainActor () -> Void
    @MainActor private var heartbeat: Task<Void, Never>?
    @MainActor private var pending = false
    @MainActor private var closed = false

    @MainActor func close() {
        closed = true
        heartbeat?.cancel()
        heartbeat = nil
    }

    @MainActor private func sendPing(_ socket: URLSessionWebSocketTask) {
        // Close the channel if the previous ping is still unanswered.
        guard !pending else { socket.cancel(); return }
        pending = true
        socket.sendPing { [weak self, weak socket] error in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.pending = false
                if error != nil { socket?.cancel() }
            }
        }
    }
    init(log: RequestLog, id: UUID, isOpen: @escaping @MainActor () -> Void) {
        self.isOpen = isOpen
        self.log = log
        self.id = id
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        Task { @MainActor in
            guard !closed, log.calls.last(where: { $0.id == id })?.status == "En curso" else { return }
            isOpen()
            log.update(id, tr("Canal abierto"), response: webSocketTask.response, sent: webSocketTask.currentRequest)
            heartbeat = Task { [weak self, weak webSocketTask] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: MercedesTiming.ping) } catch { return }
                    guard let self, !self.closed, let webSocketTask, webSocketTask.state == .running else { return }
                    self.sendPing(webSocketTask)
                }
            }
        }
    }
}
#endif
