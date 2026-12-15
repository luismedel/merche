#if os(Linux)
import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Keeps Merche's files private on Linux. Snapshots, the telemetry history and cached
/// map tiles reveal where the vehicles are, and with the usual umask (022) other users
/// could read them.
enum PrivateFiles {
    /// Creates the app's data and cache folders with mode 0700, or restricts them if they
    /// already exist, and restricts the files and folders already in the data folder to
    /// 0600 and 0700. Folders above them, such as the XDG base directories, keep their
    /// permissions. Then sets the umask to 077, so the files the app creates afterwards,
    /// including atomic writes and SQLite's journal files, are private too.
    static func protect(data: URL, cache: URL) throws {
        defer { umask(0o077) }
        try prepare(data, contents: true)
        try prepare(cache, contents: false)
    }

    private static func prepare(_ folder: URL, contents: Bool) throws {
        let manager = FileManager.default
        // Missing parent folders get the user's usual permissions.
        try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: folder.path) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        // The cache can hold thousands of map tiles; a private folder is enough to hide them.
        guard contents, let items = manager.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return }
        for case let item as URL in items {
            let kind = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard kind.isSymbolicLink != true else { continue }
            try manager.setAttributes([.posixPermissions: kind.isDirectory == true ? 0o700 : 0o600], ofItemAtPath: item.path)
        }
    }
}
#endif
