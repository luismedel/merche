#if os(Linux)
import CAdwaita
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenStreetMap tiles for the vehicle map. Following the OSM tile usage policy, it
/// identifies the app in the User-Agent, downloads only the tiles a visible map needs,
/// at most two at a time, and keeps them in ~/.cache/Merche/Teselas for a week.
@MainActor
enum MapTiles {
    struct Key: Hashable {
        let zoom: Int
        let x: Int
        let y: Int
    }

    static let size = 256.0
    static let attribution = "© OpenStreetMap"
    private static let folder = URL.cachesDirectory.appending(path: "Merche/Teselas", directoryHint: .isDirectory)
    private static let maximumAge: TimeInterval = 7 * 86400
    private static var surfaces: [Key: OpaquePointer] = [:]
    private static var order: [Key] = []
    private static var pending: [Key] = []
    private static var loading: Set<Key> = []
    private static var failed: Set<Key> = []
    private static var waiting: [() -> Void] = []

    private static let session: URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.timeoutIntervalForRequest = 20
        options.httpShouldSetCookies = false
        options.httpAdditionalHeaders = ["User-Agent": "Merche/0.2 (Linux; +https://github.com/luismedel/merche)"]
        return URLSession(configuration: options)
    }()

    /// A tile's cairo surface, or nil while it downloads. `ready` runs when it arrives.
    static func surface(_ key: Key, ready: @escaping () -> Void) -> OpaquePointer? {
        if let surface = surfaces[key] { return surface }
        if let surface = load(key, fresh: true) { return remember(key, surface) }
        // Show an expired copy, if any, while the new one downloads.
        let expired = load(key, fresh: false).map { remember(key, $0) }
        if !failed.contains(key) {
            if !loading.contains(key), !pending.contains(key) { pending.append(key) }
            waiting.append(ready)
            startDownloads()
        }
        return expired
    }

    private static func file(_ key: Key) -> URL {
        folder.appending(path: "\(key.zoom)/\(key.x)/\(key.y).png")
    }

    private static func load(_ key: Key, fresh: Bool) -> OpaquePointer? {
        let url = file(key)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date else { return nil }
        if fresh, Date().timeIntervalSince(modified) > maximumAge { return nil }
        guard let surface = cairo_image_surface_create_from_png(url.path),
              cairo_surface_status(surface) == CAIRO_STATUS_SUCCESS else { return nil }
        return surface
    }

    private static func remember(_ key: Key, _ surface: OpaquePointer) -> OpaquePointer {
        surfaces[key] = surface
        order.append(key)
        // Keep about two screens of tiles in memory.
        while order.count > 64 {
            let old = order.removeFirst()
            if let surface = surfaces.removeValue(forKey: old) { cairo_surface_destroy(surface) }
        }
        return surface
    }

    private static func startDownloads() {
        while loading.count < 2, !pending.isEmpty {
            // The newest request first: it belongs to the map as it looks now.
            let key = pending.removeLast()
            loading.insert(key)
            Task { await download(key) }
        }
    }

    private static func download(_ key: Key) async {
        let url = URL(string: "https://tile.openstreetmap.org/\(key.zoom)/\(key.x)/\(key.y).png")!
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.starts(with: [0x89, 0x50, 0x4e, 0x47]) else {
                throw URLError(.badServerResponse)
            }
            let target = file(key)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            if let surface = surfaces.removeValue(forKey: key) { cairo_surface_destroy(surface) }
            if let surface = load(key, fresh: false) { _ = remember(key, surface) }
        } catch {
            failed.insert(key)
        }
        loading.remove(key)
        let callbacks = waiting
        waiting = []
        callbacks.forEach { $0() }
        startDownloads()
    }

    /// Forgets queued downloads for a map that's no longer on screen.
    static func cancelPending() { pending.removeAll() }
}
#endif
