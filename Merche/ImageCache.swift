#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ImageCache {
    static let standard = ImageCache(directory: URL.cachesDirectory.appending(path: "Merche/Imagenes"))
    let directory: URL

    // Keep VINs and signed URL parameters out of filenames.
    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func file(base: URL, vehicle: String, view: VehicleViewpoint, reference: ImageReference,
              url: URL, fallback: Bool) -> URL {
        let variant: String
        if view == .topView {
            variant = "cenital"
        } else if let key = reference.imageKey, !key.isEmpty {
            variant = "clave:" + key
        } else {
            variant = "url:" + url.absoluteString
        }
        return file(base: base, vehicle: vehicle, view: view, variant: variant, fallback: fallback)
    }

    private func file(base: URL, vehicle: String, view: VehicleViewpoint, variant: String, fallback: Bool) -> URL {
        let parts = [base.absoluteString, vehicle, view.rawValue, variant, fallback ? "alternativa" : "principal"]
        return directory.appending(path: Self.digest(parts.joined(separator: "\u{0}")))
    }

    func cachedView(base: URL, vehicle: String, degrees: Int) -> ShowroomView? {
        for fallback in [false, true] {
            let url = file(base: base, vehicle: vehicle, view: .exterior,
                           variant: "clave:" + ShowroomView.key(degrees), fallback: fallback)
            if let entry = Entry.read(url),
               let photo = try? VehiclePhoto(id: url, view: .exterior, download: entry.original),
               !photo.hasTransparency {
                return ShowroomView(degrees: degrees, photo: photo)
            }
        }
        return nil
    }

    func cachedTopView(base: URL, vehicle: String) async -> VehiclePhoto? {
        for fallback in [false, true] {
            let url = file(base: base, vehicle: vehicle, view: .topView, variant: "cenital", fallback: fallback)
            if let entry = Entry.read(url),
               let photo = try? VehiclePhoto(id: url, view: .topView, download: entry.original) { return photo }
        }
        return nil
    }

    func cachedCover(base: URL, vehicle: String, preferredAngle: Int?) async -> ShowroomView? {
        let start = preferredAngle ?? ShowroomView.coverAngle
        let order = ShowroomView.angles.sorted { ShowroomView.distance($0, start) < ShowroomView.distance($1, start) }
        for degree in order {
            if let view = cachedView(base: base, vehicle: vehicle, degrees: degree) { return view }
        }
        return nil
    }

    struct Entry: Codable {
        private enum CodingKeys: String, CodingKey {
            case original
            case catalogVersion = "versionCatalogo"
            case httpDestination = "destinoHTTP"
            case eTagHTTP
            case lastModified = "ultimaModificacion"
            case preservesTopViewComponents = "conservaComponentesCenitales"
        }

        let original: Data
        let catalogVersion: String?
        let httpDestination: String
        var eTagHTTP: String?
        var lastModified: String?
        var preservesTopViewComponents: Bool?

        func request(_ url: URL) -> URLRequest {
            var urlRequest = URLRequest(url: url)
            if httpDestination == ImageCache.digest(url.absoluteString) {
                urlRequest.setValue(eTagHTTP, forHTTPHeaderField: "If-None-Match")
                urlRequest.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
            return urlRequest
        }

        static func read(_ file: URL) -> Self? {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? PropertyListDecoder().decode(Self.self, from: data)
        }

        func save(_ file: URL, response: HTTPURLResponse) {
            let directives = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased().split(separator: ",")
            if directives?.contains(where: { $0.trimmingCharacters(in: .whitespaces) == "no-store" }) == true {
                try? FileManager.default.removeItem(at: file)
                return
            }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? PropertyListEncoder().encode(self).write(to: file, options: .atomic)
        }
    }
}
