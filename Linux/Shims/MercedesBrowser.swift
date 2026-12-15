#if !canImport(AuthenticationServices)
import Foundation

/// Linux counterpart of the macOS `ASWebAuthenticationSession` browser.
/// The Linux interface sets `present` to show the Mercedes me sign-in page
/// and return the `rismycar://login-callback` URL that it redirects to.
@MainActor
final class MercedesBrowser {
    static var present: (@MainActor (MercedesAuthRequest) async throws -> URL)?

    func open(_ request: MercedesAuthRequest) async throws -> URL {
        guard let present = Self.present else { throw IdentityError.browser }
        try Task.checkCancellation()
        return try await present(request)
    }
}

// MercedesID.swift generates the PKCE state and verifier with Security's
// SecRandomCopyBytes. SystemRandomNumberGenerator uses getrandom(2) on Linux.
let kSecRandomDefault: Int? = nil
let errSecSuccess: Int32 = 0

func SecRandomCopyBytes(_ generator: Int?, _ count: Int, _ bytes: UnsafeMutableRawPointer) -> Int32 {
    var random = SystemRandomNumberGenerator()
    for offset in 0..<count {
        bytes.storeBytes(of: UInt8.random(in: .min ... .max, using: &random), toByteOffset: offset, as: UInt8.self)
    }
    return errSecSuccess
}
#endif
