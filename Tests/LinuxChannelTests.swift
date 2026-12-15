#if os(Linux)
import COpenSSL
import CSoup
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

/// The live channel against a local WebSocket server over TLS, with the transport the
/// app really uses. Ubuntu 24.04's libcurl has no WebSocket support, so this fails there
/// when the channel depends on Foundation's URLSessionWebSocketTask.
final class LinuxChannelTests: XCTestCase {
    private var folder: URL!
    private var server: LoopbackChannelServer!
    private var log: RequestLog!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "merche-canal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (certificate, key) = try LoopbackChannelServer.makeCertificate(in: folder)
        ChannelTLS.trustedCertificateFile = certificate.path
        let fixture = try XCTUnwrap(Bundle.fixtures.url(forResource: "telemetry", withExtension: "pb"))
        server = try LoopbackChannelServer(certificate: certificate, key: key, frame: Data(contentsOf: fixture),
                                           upgradeDelay: .seconds(3))
    }

    override func tearDown() {
        server?.stop()
        ChannelTLS.trustedCertificateFile = nil
        ChannelTiming.ping = MercedesTiming.ping
        ChannelTiming.handshake = .seconds(60)
        try? FileManager.default.removeItem(at: folder)
    }

    private func service(path: String) throws -> MercedesService {
        let connection = try Connection(base: "https://127.0.0.1:\(server.port)", consumption: "",
                                        events: "wss://127.0.0.1:\(server.port)\(path)", token: "prueba", country: "ES")
        log = RequestLog()
        return MercedesService(connection, session: URLSession(configuration: .ephemeral), log: log)
    }

    /// Waits up to 15 seconds for `condition`, letting the main actor run meanwhile.
    @MainActor
    private func wait(_ what: String, _ condition: () -> Bool) async {
        let deadline = Date.now.addingTimeInterval(15)
        while !condition() && Date.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), "Timed out waiting for \(what)")
    }

    /// The channel opens with the session's headers, decodes the server's binary frame
    /// and sends what the controls submit.
    @MainActor
    func testChannelReceivesAndSendsBinaryFrames() async throws {
        let service = try service(path: "/canal")
        defer { service.close() }
        var events: [StatusEvent] = []
        var submit: VehicleControls.Submission?
        var failure: Error?
        let listening = Task { @MainActor in
            do {
                try await service.listen(channel: { submit = $0 }, pendingItems: { Data() }, result: { _ in },
                                         receive: { events.append($0) })
            } catch {
                failure = error
            }
        }
        await wait("two telemetry events") { events.count == 2 || failure != nil }
        XCTAssertNil(failure)
        XCTAssertEqual(Set(events.map(\.branch)), [.typed, .vep])
        await wait("the channel to accept commands") { submit != nil || failure != nil }
        try await submit?(Data("orden".utf8))
        let server = server!
        await wait("the server to receive the command") { server.received.contains(Data("orden".utf8)) }
        XCTAssertEqual(server.authorizations, ["prueba"])

        listening.cancel()
        _ = await listening.value
        XCTAssertNil(submit, "Closing the channel withdraws the command sender")
        XCTAssertEqual(log.calls.first?.status, tr("Canal cerrado"))
    }

    /// Listens until the task is cancelled or the channel fails, counting the events received.
    private final class Listener {
        var events = 0
        var failure: Error?
        var finished = false
    }

    @MainActor
    private func listen(_ service: MercedesService, into listener: Listener) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                try await service.listen(channel: { _ in }, pendingItems: { Data() }, result: { _ in },
                                         receive: { _ in listener.events += 1 })
            } catch {
                listener.failure = error
            }
            listener.finished = true
        }
    }

    /// A slow upgrade must not count against the heartbeat: libsoup sends its first ping one
    /// interval after the handshake, so the channel stays open through the pings that follow.
    @MainActor
    func testSlowHandshakeStaysOpenThroughItsPings() async throws {
        ChannelTiming.ping = .seconds(1)
        ChannelTiming.handshake = .seconds(10)
        let service = try service(path: "/lento") // The upgrade takes 3 seconds.
        defer { service.close() }
        let listener = Listener()
        let listening = listen(service, into: listener)
        await wait("the telemetry events") { listener.events == 2 || listener.finished }
        // Two heartbeat checks after opening, with pings and pongs every second.
        try await Task.sleep(for: .seconds(4.5))
        XCTAssertFalse(listener.finished, "The channel closed: \(String(describing: listener.failure))")
        XCTAssertEqual(log.calls.first?.status, tr("Canal abierto"))
        listening.cancel()
        _ = await listening.value
    }

    /// A handshake that stalls times out with an error the garage retries.
    @MainActor
    func testStalledHandshakeTimesOutSoTheGarageRetries() async throws {
        ChannelTiming.handshake = .seconds(1)
        let service = try service(path: "/lento")
        defer { service.close() }
        let listener = Listener()
        await listen(service, into: listener).value
        let failure = try XCTUnwrap(listener.failure)
        XCTAssertEqual((failure as? URLError)?.code, .timedOut, "\(failure)")
        XCTAssertNotNil(MercedesTiming.reconnectDelay(failure, attempts: 0))
    }

    /// Cancelling the listening task during the handshake still stops the retries.
    @MainActor
    func testCancellingDuringTheHandshakeStopsRetrying() async throws {
        ChannelTiming.handshake = .seconds(10)
        let service = try service(path: "/lento")
        defer { service.close() }
        let listener = Listener()
        let listening = listen(service, into: listener)
        try await Task.sleep(for: .milliseconds(500))
        listening.cancel()
        await listening.value
        let failure = try XCTUnwrap(listener.failure)
        XCTAssertTrue(failure is CancellationError, "\(failure)")
        XCTAssertNil(MercedesTiming.reconnectDelay(failure, attempts: 0))
    }

    /// A message in fragments arrives whole, and the 4 MiB limit applies to the whole message.
    @MainActor
    func testFragmentedMessagesAreJoinedAndLimited() async throws {
        let joined = try service(path: "/fragmentos")
        defer { joined.close() }
        let listener = Listener()
        let listening = listen(joined, into: listener)
        await wait("the fragmented events") { listener.events == 2 || listener.finished }
        XCTAssertEqual(listener.events, 2)
        XCTAssertNil(listener.failure)
        listening.cancel()
        await listening.value

        // Two fragments of 2,300 KiB: each fits, the message doesn't.
        let large = try service(path: "/grande")
        defer { large.close() }
        let oversized = Listener()
        await listen(large, into: oversized).value
        XCTAssertEqual(oversized.events, 0)
        let failure = try XCTUnwrap(oversized.failure)
        XCTAssertEqual((failure as? URLError)?.code, .dataLengthExceedsMaximum, "\(failure)")
    }

    /// A rejected handshake reports its HTTP status, which drives the token refresh.
    @MainActor
    func testRejectedHandshakeReportsItsStatus() async throws {
        let service = try service(path: "/rechazo")
        defer { service.close() }
        do {
            try await service.listen(channel: { _ in }, pendingItems: { Data() }, result: { _ in }, receive: { _ in })
            XCTFail("The handshake should fail")
        } catch AppError.http(let status) {
            XCTAssertEqual(status, 401)
        }
    }
}

/// A WebSocket server on 127.0.0.1 over TLS, built with libsoup, on its own GLib thread.
/// - `/canal` records the Authorization header, sends `frame` and records what the client sends.
/// - `/lento` does the same after holding the upgrade for `upgradeDelay`.
/// - `/rechazo` answers 401.
/// - `/fragmentos` sends `frame` as one message in two fragments, written as raw frames.
/// - `/grande` sends one message of 4,710,400 bytes in two fragments, each under 4 MiB.
final class LoopbackChannelServer: @unchecked Sendable {
    private final class Recorder: @unchecked Sendable {
        let frame: Data
        let upgradeDelay: UInt32
        let state = OSAllocatedUnfairLock(initialState: (authorizations: [String](), received: [Data]()))
        var objects: [UnsafeMutableRawPointer] = [] // Used only on the server's thread.
        init(frame: Data, upgradeDelay: UInt32) {
            self.frame = frame
            self.upgradeDelay = upgradeDelay
        }
    }

    /// The server runs apart from the channel's thread, so its blocking writes can't stall the client.
    static let thread = GLibThread(name: "Merche.testServer")

    let port: Int
    private let recorder: Recorder
    private let server: UnsafeMutableRawPointer

    var authorizations: [String] { recorder.state.withLock { $0.authorizations } }
    var received: [Data] { recorder.state.withLock { $0.received } }

    /// A self-signed certificate for 127.0.0.1, made with the openssl command.
    static func makeCertificate(in folder: URL) throws -> (certificate: URL, key: URL) {
        let certificate = folder.appending(path: "servidor.pem"), key = folder.appending(path: "clave.pem")
        let openssl = Process()
        openssl.executableURL = URL(filePath: "/usr/bin/env")
        openssl.arguments = ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                             "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
                             "-keyout", key.path, "-out", certificate.path]
        openssl.standardOutput = FileHandle.nullDevice
        openssl.standardError = FileHandle.nullDevice
        try openssl.run()
        openssl.waitUntilExit()
        guard openssl.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return (certificate, key)
    }

    init(certificate: URL, key: URL, frame: Data, upgradeDelay: Duration = .zero) throws {
        let milliseconds = UInt32(upgradeDelay.components.seconds * 1000 + upgradeDelay.components.attoseconds / 1_000_000_000_000_000)
        let recorder = Recorder(frame: frame, upgradeDelay: milliseconds)
        self.recorder = recorder
        let context = Unmanaged.passUnretained(recorder).toOpaque()
        let accept: SoupServerWebsocketCallback = { _, message, _, connection, data in
            let recorder = Unmanaged<Recorder>.fromOpaque(data!).takeUnretainedValue()
            let headers = soup_server_message_get_request_headers(message)
            let authorization = soup_message_headers_get_one(headers, "Authorization").map { String(cString: $0) } ?? ""
            recorder.state.withLock { $0.authorizations.append(authorization) }
            g_object_ref(UnsafeMutableRawPointer(connection))
            recorder.objects.append(UnsafeMutableRawPointer(connection!))
            onWebSocketMessage(connection) { _, bytes in
                let data = Data(bytes)
                recorder.state.withLock { $0.received.append(data) }
            }
            recorder.frame.withUnsafeBytes { bytes in
                soup_websocket_connection_send_binary(connection, bytes.baseAddress, gsize(bytes.count))
            }
        }
        let result: Result<(UnsafeMutableRawPointer, Int), Error> = Self.thread.sync {
            var error: UnsafeMutablePointer<GError>?
            guard let tls = g_tls_certificate_new_from_files(certificate.path, key.path, &error) else {
                return .failure(URLError(.secureConnectionFailed, userInfo: [NSLocalizedDescriptionKey: takeErrorMessage(error) ?? "TLS"]))
            }
            let server = UnsafeMutableRawPointer(g_object_new_with_properties(soup_server_get_type(), 0, nil, nil)!)
            let soup = server.assumingMemoryBound(to: SoupServer.self)
            soup_server_set_tls_certificate(soup, tls)
            g_object_unref(UnsafeMutableRawPointer(tls))
            soup_server_add_websocket_handler(soup, "/canal", nil, nil, accept, context, nil)
            soup_server_add_websocket_handler(soup, "/lento", nil, nil, accept, context, nil)
            soup_server_add_early_handler(soup, "/lento", { _, message, _, _, data in
                let recorder = Unmanaged<Recorder>.fromOpaque(data!).takeUnretainedValue()
                soup_server_message_pause(message)
                g_object_ref(UnsafeMutableRawPointer(message))
                let source = g_timeout_source_new(recorder.upgradeDelay)
                g_source_set_callback(source, { message in
                    soup_server_message_unpause(OpaquePointer(message))
                    g_object_unref(message)
                    return 0 // G_SOURCE_REMOVE
                }, UnsafeMutableRawPointer(message), nil)
                g_source_attach(source, LoopbackChannelServer.thread.context)
                g_source_unref(source)
            }, context, nil)
            soup_server_add_handler(soup, "/rechazo", { _, message, _, _, _ in
                soup_server_message_set_status(message, 401, nil)
            }, nil, nil)
            soup_server_add_handler(soup, "/fragmentos", { _, message, _, _, data in
                let recorder = Unmanaged<Recorder>.fromOpaque(data!).takeUnretainedValue()
                let half = recorder.frame.count / 2
                LoopbackChannelServer.upgradeRaw(message, recorder, fragments: [recorder.frame.prefix(half), recorder.frame.dropFirst(half)])
            }, context, nil)
            soup_server_add_handler(soup, "/grande", { _, message, _, _, data in
                let recorder = Unmanaged<Recorder>.fromOpaque(data!).takeUnretainedValue()
                let fragment = Data(count: 2_300 * 1024)
                LoopbackChannelServer.upgradeRaw(message, recorder, fragments: [fragment, fragment])
            }, context, nil)
            let flags = SoupServerListenOptions(rawValue: SOUP_SERVER_LISTEN_HTTPS.rawValue | SOUP_SERVER_LISTEN_IPV4_ONLY.rawValue)
            guard soup_server_listen_local(soup, 0, flags, &error) != 0 else {
                g_object_unref(server)
                return .failure(URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: takeErrorMessage(error) ?? "listen"]))
            }
            let uris = soup_server_get_uris(soup)
            let port = uris.map { Int(g_uri_get_port(OpaquePointer($0.pointee.data))) } ?? 0
            g_slist_free_full(uris) { g_uri_unref(OpaquePointer($0)) }
            return .success((server, port))
        }
        (server, port) = try result.get()
    }

    /// Answers the upgrade itself and writes one binary message as raw frames, one per fragment:
    /// libsoup sends every message as a single frame.
    private static func upgradeRaw(_ message: OpaquePointer?, _ recorder: Recorder, fragments: [Data]) {
        let headers = soup_server_message_get_request_headers(message)
        let key = soup_message_headers_get_one(headers, "Sec-WebSocket-Key").map { String(cString: $0) } ?? ""
        let digest = Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8).withUnsafeBytes { input in
            var output = [UInt8](repeating: 0, count: Int(EVP_MAX_MD_SIZE))
            var size: UInt32 = 0
            EVP_Digest(input.baseAddress, input.count, &output, &size, EVP_sha1(), nil)
            return Data(output.prefix(Int(size)))
        }
        var bytes = Data(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
                          "Sec-WebSocket-Accept: \(digest.base64EncodedString())\r\n\r\n").utf8)
        for (index, fragment) in fragments.enumerated() {
            let final = index == fragments.count - 1
            bytes.append((final ? 0x80 : 0) | (index == 0 ? 0x02 : 0x00)) // FIN, then binary or continuation
            // The shortest length encoding, which the protocol requires.
            switch fragment.count {
            case ..<126: bytes.append(UInt8(fragment.count))
            case ..<65_536:
                bytes.append(126)
                bytes.append(contentsOf: withUnsafeBytes(of: UInt16(fragment.count).bigEndian, Array.init))
            default:
                bytes.append(127)
                bytes.append(contentsOf: withUnsafeBytes(of: UInt64(fragment.count).bigEndian, Array.init))
            }
            bytes.append(fragment)
        }
        guard let stream = soup_server_message_steal_connection(message) else { return }
        recorder.objects.append(UnsafeMutableRawPointer(stream))
        bytes.withUnsafeBytes { buffer in
            var written: gsize = 0
            _ = g_output_stream_write_all(g_io_stream_get_output_stream(stream), buffer.baseAddress, gsize(buffer.count), &written, nil, nil)
        }
    }

    func stop() {
        let server = server, recorder = recorder
        Self.thread.sync {
            for object in recorder.objects { g_object_unref(object) }
            recorder.objects = []
            soup_server_disconnect(server.assumingMemoryBound(to: SoupServer.self))
            g_object_unref(server)
        }
    }
}
#endif
