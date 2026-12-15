#if os(Linux)
import CSoup
import Foundation

/// A thread that runs its own GLib main context. The live channel's libsoup objects live
/// and signal there, so they work without GTK's main loop, as in `swift test`.
final class GLibThread: @unchecked Sendable {
    static let shared = GLibThread(name: "Merche.channel")

    let context: OpaquePointer

    init(name: String) {
        nonisolated(unsafe) let context = g_main_context_new()!
        self.context = context
        let thread = Thread {
            g_main_context_push_thread_default(context)
            let loop = g_main_loop_new(context, 0)
            g_main_loop_run(loop)
        }
        thread.name = name
        thread.start()
    }

    /// Runs `body` on the thread. GLib objects that `body` creates belong to its context.
    func run(_ body: @escaping () -> Void) {
        let work = Unmanaged.passRetained(Work(body)).toOpaque()
        g_main_context_invoke_full(context, 0, { data in
            Unmanaged<Work>.fromOpaque(data!).takeRetainedValue().body()
            return 0 // G_SOURCE_REMOVE
        }, work, nil)
    }

    /// Runs `body` on the thread and waits for its result. Don't call it from the thread itself.
    func sync<T>(_ body: @escaping () -> T) -> T {
        let result = OSAllocatedUnfairLock<T?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        run {
            let value = body()
            result.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        return result.withLock { $0! }
    }

    private final class Work {
        let body: () -> Void
        init(_ body: @escaping () -> Void) { self.body = body }
    }
}

// MARK: - Signals on any thread

/// Holds a Swift closure for the lifetime of a signal connection.
private final class SignalHandler<Function> {
    let function: Function
    init(_ function: Function) { self.function = function }
}

private let releaseSignalHandler: GClosureNotify = { data, _ in
    guard let data else { return }
    Unmanaged<AnyObject>.fromOpaque(data).release()
}

private func signalHandler<Function>(_ data: UnsafeMutableRawPointer?) -> Function {
    (Unmanaged<AnyObject>.fromOpaque(data!).takeUnretainedValue() as! SignalHandler<Function>).function
}

private func connect<Function>(_ instance: OpaquePointer?, _ signal: String, _ function: Function, thunk: GCallback) {
    let data = Unmanaged.passRetained(SignalHandler(function) as AnyObject).toOpaque()
    g_signal_connect_data(UnsafeMutableRawPointer(instance), signal, thunk, data, releaseSignalHandler, GConnectFlags(rawValue: 0))
}

/// Signals with no arguments besides the instance, such as SoupWebsocketConnection::closed.
func onSignal(_ instance: OpaquePointer?, _ signal: String, _ action: @escaping () -> Void) {
    typealias Function = () -> Void
    let thunk: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Void = { _, data in
        (signalHandler(data) as Function)()
    }
    connect(instance, signal, action as Function, thunk: unsafeBitCast(thunk, to: GCallback.self))
}

/// Signals with one pointer argument, such as ::error (a GError) and ::pong (a GBytes).
func onSignal(_ instance: OpaquePointer?, _ signal: String, _ action: @escaping (UnsafeMutableRawPointer?) -> Void) {
    typealias Function = (UnsafeMutableRawPointer?) -> Void
    let thunk: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, argument, data in
        (signalHandler(data) as Function)(argument)
    }
    connect(instance, signal, action as Function, thunk: unsafeBitCast(thunk, to: GCallback.self))
}

/// SoupWebsocketConnection::message: the type and the bytes of a complete message, after
/// libsoup joins its fragments. The buffer is valid only during the call.
func onWebSocketMessage(_ instance: OpaquePointer?, _ action: @escaping (Int32, UnsafeRawBufferPointer) -> Void) {
    typealias Function = (Int32, UnsafeRawBufferPointer) -> Void
    let thunk: @convention(c) (OpaquePointer?, Int32, OpaquePointer?, UnsafeMutableRawPointer?) -> Void = { _, type, bytes, data in
        var size: gsize = 0
        let start = g_bytes_get_data(bytes, &size)
        (signalHandler(data) as Function)(type, UnsafeRawBufferPointer(start: start, count: start == nil ? 0 : Int(size)))
    }
    connect(instance, "message", action as Function, thunk: unsafeBitCast(thunk, to: GCallback.self))
}

/// The message of a GError, then frees it.
func takeErrorMessage(_ error: UnsafeMutablePointer<GError>?) -> String? {
    guard let error else { return nil }
    defer { g_error_free(error) }
    return error.pointee.message.map { String(cString: $0) }
}
#endif
