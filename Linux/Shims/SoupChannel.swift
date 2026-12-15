#if os(Linux)
import CSoup
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The live channel's WebSocket on Linux, with libsoup. Foundation's
/// URLSessionWebSocketTask relies on libcurl's WebSocket support, which distributions
/// such as Ubuntu 24.04 leave out. libsoup already comes with WebKitGTK.
///
/// The libsoup objects live on `GLibThread.shared`. Like the macOS channel, the
/// connection sends the request's headers, refuses redirects and limits messages to
/// `maximumMessageSize`, counting a fragmented message as a whole. libsoup sends a ping
/// every `pingInterval` seconds; the caller closes a channel whose pings go unanswered.
final class SoupChannel: @unchecked Sendable {
    private struct Shared {
        var response: HTTPURLResponse?
        var pongs = 0
        var failure: Error?
        var opened = false
    }

    private let request: URLRequest
    private let maximumMessageSize: Int
    private let pingInterval: UInt32
    private let worker = GLibThread.shared
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private let frames: AsyncThrowingStream<Data, Error>
    private let sink: AsyncThrowingStream<Data, Error>.Continuation
    private nonisolated(unsafe) var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator

    // Used only on the worker thread.
    private nonisolated(unsafe) var session: UnsafeMutablePointer<SoupSession>?
    private nonisolated(unsafe) var message: OpaquePointer?
    private nonisolated(unsafe) var connection: OpaquePointer?
    private nonisolated(unsafe) var cancellable: UnsafeMutablePointer<GCancellable>?
    private nonisolated(unsafe) var closing = false

    /// The handshake response, once the server answered.
    var response: HTTPURLResponse? { shared.withLock { $0.response } }

    init(request: URLRequest, maximumMessageSize: Int, pingInterval: Duration) {
        self.request = request
        self.maximumMessageSize = maximumMessageSize
        self.pingInterval = UInt32(max(1, pingInterval.components.seconds))
        (frames, sink) = AsyncThrowingStream.makeStream(of: Data.self)
        iterator = frames.makeAsyncIterator()
    }

    deinit {
        let session = session, message = message, connection = connection, cancellable = cancellable
        worker.run {
            if let connection {
                if soup_websocket_connection_get_state(connection) == SOUP_WEBSOCKET_STATE_OPEN {
                    soup_websocket_connection_close(connection, 1001, nil)
                }
                g_signal_handlers_destroy(UnsafeMutableRawPointer(connection))
                g_object_unref(UnsafeMutableRawPointer(connection))
            }
            if let message { g_object_unref(UnsafeMutableRawPointer(message)) }
            if let session { g_object_unref(UnsafeMutableRawPointer(session)) }
            if let cancellable { g_object_unref(UnsafeMutableRawPointer(cancellable)) }
        }
    }

    /// Opens the connection. A handshake answered with 400–599 throws `AppError.http`, and
    /// one that takes longer than `timeout` throws `URLError(.timedOut)`, so the caller retries.
    func open(timeout: Duration) async throws {
        let timer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, !self.shared.withLock({ $0.opened }) else { return }
            self.close(failure: URLError(.timedOut))
        }
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            worker.run { self.start(continuation) }
        }
    }

    /// Why the channel is closing: what `close(failure:)` recorded, or a cancellation.
    private var closingFailure: Error { shared.withLock { $0.failure } ?? CancellationError() }

    /// The next binary message. Throws once the channel closes.
    func receive() async throws -> Data {
        guard let data = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return data
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            worker.run {
                guard let connection = self.connection, soup_websocket_connection_get_state(connection) == SOUP_WEBSOCKET_STATE_OPEN else {
                    return continuation.resume(throwing: URLError(.networkConnectionLost))
                }
                data.withUnsafeBytes { bytes in
                    soup_websocket_connection_send_binary(connection, bytes.baseAddress, gsize(bytes.count))
                }
                continuation.resume()
            }
        }
    }

    /// Closes the channel. `receive()` then throws `failure`.
    func close(failure: Error = CancellationError()) {
        shared.withLock { if $0.failure == nil { $0.failure = failure } }
        worker.run {
            self.closing = true
            if let cancellable = self.cancellable { g_cancellable_cancel(cancellable) }
            if let connection = self.connection, soup_websocket_connection_get_state(connection) == SOUP_WEBSOCKET_STATE_OPEN {
                soup_websocket_connection_close(connection, 1001, nil)
            } else {
                self.finish()
            }
        }
    }

    /// Pongs received so far. Each ping libsoup sends is answered with one.
    var pongs: Int { shared.withLock { $0.pongs } }

    // MARK: - Worker thread

    private func start(_ continuation: CheckedContinuation<Void, Error>) {
        guard !closing else { return continuation.resume(throwing: closingFailure) }
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return continuation.resume(throwing: URLError(.badURL))
        }
        // libsoup opens WebSockets from http and https addresses.
        components.scheme = components.scheme?.lowercased() == "ws" ? "http" : "https"
        guard let address = components.string, let message = soup_message_new("GET", address) else {
            return continuation.resume(throwing: URLError(.badURL))
        }
        let session = soup_session_new()!
        self.session = session
        self.message = message
        if let file = ChannelTLS.trustedCertificateFile {
            var error: UnsafeMutablePointer<GError>?
            guard let database = g_tls_file_database_new(file, &error) else {
                let text = takeErrorMessage(error) ?? file
                return continuation.resume(throwing: URLError(.secureConnectionFailed, userInfo: [NSLocalizedDescriptionKey: text]))
            }
            soup_session_set_tls_database(session, database)
            g_object_unref(UnsafeMutableRawPointer(database))
        }
        let headers = soup_message_get_request_headers(message)
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            soup_message_headers_replace(headers, name, value)
        }
        soup_message_add_flags(message, SOUP_MESSAGE_NO_REDIRECT)
        cancellable = g_cancellable_new()
        let pending = Unmanaged.passRetained(Pending(self, continuation)).toOpaque()
        soup_session_websocket_connect_async(session, message, nil, nil, 0, cancellable, { source, result, data in
            let pending = Unmanaged<Pending>.fromOpaque(data!).takeRetainedValue()
            pending.channel.connected(UnsafeMutableRawPointer(source)?.assumingMemoryBound(to: SoupSession.self), result, pending.continuation)
        }, pending)
    }

    private final class Pending {
        let channel: SoupChannel
        let continuation: CheckedContinuation<Void, Error>
        init(_ channel: SoupChannel, _ continuation: CheckedContinuation<Void, Error>) {
            self.channel = channel
            self.continuation = continuation
        }
    }

    private func connected(_ session: UnsafeMutablePointer<SoupSession>?, _ result: OpaquePointer?, _ continuation: CheckedContinuation<Void, Error>) {
        var error: UnsafeMutablePointer<GError>?
        let connection = soup_session_websocket_connect_finish(session, result, &error)
        let status = Int(soup_message_get_status(message).rawValue)
        if status > 0 {
            var fields: [String: String] = [:]
            withUnsafeMutablePointer(to: &fields) { pointer in
                soup_message_headers_foreach(soup_message_get_response_headers(message), { name, value, data in
                    guard let name, let value else { return }
                    data!.assumingMemoryBound(to: [String: String].self).pointee[String(cString: name)] = String(cString: value)
                }, pointer)
            }
            let response = request.url.flatMap { HTTPURLResponse(url: $0, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields) }
            shared.withLock { $0.response = response }
        }
        guard let connection else {
            let text = takeErrorMessage(error) ?? tr("No se pudo abrir el canal.")
            if closing { return continuation.resume(throwing: closingFailure) }
            if (400...599).contains(status) { return continuation.resume(throwing: AppError.http(status)) }
            return continuation.resume(throwing: URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: text]))
        }
        self.connection = connection
        soup_websocket_connection_set_max_incoming_payload_size(connection, guint64(maximumMessageSize))
        soup_websocket_connection_set_keepalive_interval(connection, pingInterval)
        // libsoup limits each frame. Limit the whole message too, before copying it.
        let limit = maximumMessageSize
        onWebSocketMessage(connection) { [weak self] type, bytes in
            guard let self, type == Int32(SOUP_WEBSOCKET_DATA_BINARY.rawValue) else { return }
            guard bytes.count <= limit else {
                return self.close(failure: URLError(.dataLengthExceedsMaximum))
            }
            self.sink.yield(Data(bytes))
        }
        onSignal(connection, "pong") { [weak self] _ in self?.shared.withLock { $0.pongs += 1 } }
        onSignal(connection, "error") { [weak self] error in
            let text = error.map { String(cString: $0.assumingMemoryBound(to: GError.self).pointee.message) }
            self?.shared.withLock {
                if $0.failure == nil { $0.failure = URLError(.networkConnectionLost, userInfo: [NSLocalizedDescriptionKey: text ?? ""]) }
            }
        }
        onSignal(connection, "closed") { [weak self] in self?.finish() }
        if closing {
            soup_websocket_connection_close(connection, 1001, nil)
            return continuation.resume(throwing: closingFailure)
        }
        shared.withLock { $0.opened = true }
        continuation.resume()
    }

    private func finish() {
        let failure = shared.withLock { $0.failure } ?? URLError(.networkConnectionLost)
        sink.finish(throwing: failure)
    }
}
#endif

#if os(Linux)
/// Tests trust their own certificate for the loopback channel server.
enum ChannelTLS {
    /// A PEM file of certificates that replaces the system's trusted authorities.
    nonisolated(unsafe) static var trustedCertificateFile: String?
}
#endif

#if os(Linux)
/// The live channel's timing on Linux. Tests shorten it.
enum ChannelTiming {
    /// How often libsoup pings the server.
    nonisolated(unsafe) static var ping = MercedesTiming.ping
    /// How long the handshake may take, like a request's default timeout on macOS.
    nonisolated(unsafe) static var handshake: Duration = .seconds(60)
}
#endif
