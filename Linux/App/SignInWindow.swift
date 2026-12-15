#if os(Linux)
import CAdwaita
import CWebKit
import Foundation

/// Shows the Mercedes me sign-in page in a WebKitGTK window and returns the
/// `rismycar://login-callback` URL it redirects to. Like the macOS browser
/// session, it uses an ephemeral network session that keeps no cookies.
@MainActor
final class SignInWindow {
    private let window: Widget
    private var continuation: CheckedContinuation<URL, Error>?

    static func present(_ request: MercedesAuthRequest, parent: Widget?) async throws -> URL {
        try await present(request.authorization, parent: parent)
    }

    static func present(_ page: URL, parent: Widget?) async throws -> URL {
        let sheet = SignInWindow(parent: parent)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                sheet.continuation = continuation
                sheet.open(page)
            }
        } onCancel: {
            Task { @MainActor in sheet.finish(.failure(CancellationError())) }
        }
    }

    private init(parent: Widget?) {
        window = adw_window_new()!
        gtk_window_set_title(cast(window), tr("Entrar con Mercedes me"))
        gtk_window_set_default_size(cast(window), 480, 720)
        gtk_window_set_modal(cast(window), 1)
        if let parent { gtk_window_set_transient_for(cast(window), cast(parent)) }
    }

    private func open(_ url: URL) {
        let session = webkit_network_session_new_ephemeral()
        let view = Self.webView(session: session)
        g_object_unref(session)

        // Catch the app's callback scheme before WebKit tries to load it.
        onBool2(view, "decide-policy") { [weak self] decision, kind in
            guard let self, UInt32(truncatingIfNeeded: UInt(bitPattern: kind)) == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION.rawValue,
                  let action = webkit_navigation_policy_decision_get_navigation_action(cast(decision)),
                  let target = Self.callback(webkit_uri_request_get_uri(webkit_navigation_action_get_request(action)))
            else { return false }
            webkit_policy_decision_ignore(cast(decision))
            self.finish(.success(target))
            return true
        }
        onBool(window, "close-request") { [weak self] in
            // GTK destroys the window after this handler returns false.
            self?.finish(.failure(CancellationError()), closing: false)
            return false
        }

        let toolbar = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(cast(toolbar), adw_header_bar_new())
        gtk_widget_set_vexpand(view, 1)
        adw_toolbar_view_set_content(cast(toolbar), view)
        adw_window_set_content(cast(window), toolbar)
        webkit_web_view_load_uri(cast(view), url.absoluteString)
        gtk_window_present(cast(window))
    }

    private static func webView(session: OpaquePointer?) -> Widget {
        var value = GValue()
        g_value_init(&value, webkit_network_session_get_type())
        g_value_set_object(&value, UnsafeMutableRawPointer(session))
        defer { g_value_unset(&value) }
        let object = "network-session".withCString { name in
            var names: [UnsafePointer<CChar>?] = [name]
            return g_object_new_with_properties(webkit_web_view_get_type(), 1, &names, &value)
        }
        // A floating reference, like gtk_*_new(): the toolbar view takes ownership.
        return cast(object)!
    }

    private static func callback(_ uri: UnsafePointer<CChar>?) -> URL? {
        guard let uri, let url = URL(string: String(cString: uri)),
              url.scheme == MercedesAuthRequest.callback.scheme else { return nil }
        return url
    }

    private func finish(_ result: Result<URL, Error>, closing: Bool = true) {
        guard let pending = continuation else { return }
        continuation = nil
        if closing { gtk_window_destroy(cast(window)) }
        pending.resume(with: result)
    }
}
#endif
