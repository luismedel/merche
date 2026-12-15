#if !canImport(CryptoKit)
import COpenSSL
import Foundation

/// The subset of CryptoKit's `SHA256` that Merche uses, backed by OpenSSL on Linux.
enum SHA256 {
    static func hash(data: Data) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(EVP_MAX_MD_SIZE))
        var length: UInt32 = 0
        let ok = data.withUnsafeBytes { bytes in
            EVP_Digest(bytes.baseAddress, bytes.count, &digest, &length, EVP_sha256(), nil)
        }
        precondition(ok == 1 && length == 32, "OpenSSL SHA-256 failed")
        return Array(digest.prefix(Int(length)))
    }
}
#endif
