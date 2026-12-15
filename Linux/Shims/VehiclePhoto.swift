#if !canImport(ImageIO)
import CArchive
import CGdkPixbuf
import Foundation

/// One part of a top-view package, such as an open door, as on macOS.
struct TopViewLayer {
    /// The cropped layer as PNG.
    let image: Data
    let frameRect: CGRect // Fraction of the body rectangle, including doors that extend past its bounds.
}

/// Linux counterpart of the macOS `VehiclePhoto` in Merche/VehicleImage.swift.
/// It validates downloads and prepares the same top-view layers with GdkPixbuf.
/// The Linux interface decodes `original`, `mapSilhouette` and the layers.
struct VehiclePhoto: Identifiable {
    let id: URL
    let view: VehicleViewpoint
    let original: Data
    /// The cropped top view for the map marker, as PNG.
    let mapSilhouette: Data?
    let topViewLayers: [String: TopViewLayer]
    let hasTransparency: Bool
    let pixels: CGSize

    init(id: URL, view: VehicleViewpoint, download: Data) throws {
        self.id = id
        self.view = view
        var components: [String: Data] = [:]
        if view == .topView, download.starts(with: [0x50, 0x4b, 0x03, 0x04]) {
            guard let parts = TopViewPackage.components(download, names: TopViewSilhouette.names),
                  let base = parts["car"] else { throw AppError.formatError }
            components = parts
            original = base
        } else { original = download }
        guard let image = PixelBuffer(original) else { throw AppError.formatError }
        if view == .topView, let base = image.thumbnail(maxPixelSize: 512), let rect = base.outline() {
            mapSilhouette = base.cropped(to: rect)?.png()
            components.removeValue(forKey: "car")
            topViewLayers = components.compactMapValues { data in
                guard let layer = PixelBuffer(data)?.thumbnail(maxPixelSize: 512),
                      layer.width == base.width, layer.height == base.height,
                      let area = layer.outline(), let image = layer.cropped(to: area)?.png() else { return nil }
                return TopViewLayer(image: image, frameRect: CGRect(x: (area.minX - rect.minX) / rect.width,
                    y: (area.minY - rect.minY) / rect.height, width: area.width / rect.width, height: area.height / rect.height))
            }
        } else { mapSilhouette = nil; topViewLayers = [:] }
        hasTransparency = image.hasTransparentPixels
        pixels = CGSize(width: image.width, height: image.height)
    }
}

/// The part names in top-view packages, as on macOS.
enum TopViewSilhouette {
    static let names: Set<String> = {
        var allValues: Set<String> = ["car", "cowl", "trunk_open", "trunk_unlock", "sunroof_open", "sunroof_ventilate", "rooftop_open", "bigflipwindow_open"]
        for side in ["frontleft", "frontright", "rearleft", "rearright"] {
            allValues.formUnion(["tire_" + side, "door_" + side + "_open", "door_" + side + "_unlock"])
            for window in ["open", "ventilate"] {
                for door in ["opened", "closed"] { allValues.insert("window_\(side)_\(window)door\(door)") }
            }
        }
        return allValues
    }()
}

/// Port of Merche/TopViewImage.m: reads the named images from a top-view zip package.
enum TopViewPackage {
    static func components(_ package: Data, names: Set<String>) -> [String: Data]? {
        guard let archive = archive_read_new() else { return nil }
        defer { archive_read_free(archive) }
        var components: [String: Data] = [:]
        var layerBytes = 0
        let opened = package.withUnsafeBytes { bytes -> Bool in
            guard archive_read_support_format_zip(archive) == ARCHIVE_OK,
                  archive_read_open_memory(archive, bytes.baseAddress, bytes.count) == ARCHIVE_OK else { return false }
            var entry: OpaquePointer?
            for _ in 0..<512 {
                guard archive_read_next_header(archive, &entry) == ARCHIVE_OK, let entry else { break }
                guard let path = archive_entry_pathname(entry) else { continue }
                let file = URL(filePath: String(cString: path)).deletingPathExtension().lastPathComponent.lowercased()
                guard let key = names.first(where: { file == $0 || file.hasSuffix("_" + $0) }), components[key] == nil else { continue }
                let length = Int(archive_entry_size(entry))
                let base = key == "car"
                guard length > 0, length <= 16 * 1024 * 1024, base || layerBytes + length <= 32 * 1024 * 1024 else { continue }
                var data = Data(count: length)
                var read = 0
                data.withUnsafeMutableBytes { buffer in
                    while read < length {
                        let n = archive_read_data(archive, buffer.baseAddress! + read, length - read)
                        if n <= 0 { break }
                        read += n
                    }
                }
                if read == length {
                    components[key] = data
                    if !base { layerBytes += read }
                }
            }
            return true
        }
        guard opened else { return nil }
        return components["car"] != nil ? components : nil
    }
}

/// A decoded image held by GdkPixbuf.
final class PixelBuffer {
    let pixbuf: OpaquePointer

    var width: Int { Int(gdk_pixbuf_get_width(pixbuf)) }
    var height: Int { Int(gdk_pixbuf_get_height(pixbuf)) }

    private init(owning pixbuf: OpaquePointer) { self.pixbuf = pixbuf }
    deinit { g_object_unref(UnsafeMutableRawPointer(pixbuf)) }

    /// Decodes an image and applies its EXIF orientation.
    convenience init?(_ data: Data) {
        guard !data.isEmpty, let loader = gdk_pixbuf_loader_new() else { return nil }
        defer { g_object_unref(loader) }
        var writeError: UnsafeMutablePointer<GError>?
        var closeError: UnsafeMutablePointer<GError>?
        let written = data.withUnsafeBytes { bytes in
            gdk_pixbuf_loader_write(loader, bytes.baseAddress?.assumingMemoryBound(to: guchar.self), gsize(bytes.count), &writeError)
        }
        // The loader must be closed even after a failed write.
        let closed = gdk_pixbuf_loader_close(loader, &closeError)
        if let writeError { g_error_free(writeError) }
        if let closeError { g_error_free(closeError) }
        guard written != 0, closed != 0, let decoded = gdk_pixbuf_loader_get_pixbuf(loader),
              let oriented = gdk_pixbuf_apply_embedded_orientation(decoded) else { return nil }
        self.init(owning: oriented)
    }

    /// Like the macOS check, an alpha channel alone isn't enough: some pixel must be translucent.
    var hasTransparentPixels: Bool {
        guard let rgba = rgba() else { return false }
        return rgba.pixels.withUnsafeBufferPointer { bytes in
            for y in 0..<height {
                let row = y * rgba.stride
                for x in 0..<width where bytes[row + x * 4 + 3] < 255 { return true }
            }
            return false
        }
    }

    /// Scales the image down so that its longer side is at most `maxPixelSize`.
    func thumbnail(maxPixelSize: Int) -> PixelBuffer? {
        let longest = max(width, height)
        guard longest > maxPixelSize else { return copy() }
        let scale = Double(maxPixelSize) / Double(longest)
        let w = max(1, Int((Double(width) * scale).rounded())), h = max(1, Int((Double(height) * scale).rounded()))
        return gdk_pixbuf_scale_simple(pixbuf, Int32(w), Int32(h), GDK_INTERP_BILINEAR).map(PixelBuffer.init(owning:))
    }

    /// The bounds of the pixels with alpha of at least 32, as on macOS.
    func outline() -> CGRect? {
        guard let rgba = rgba() else { return CGRect(x: 0, y: 0, width: width, height: height) }
        var x0 = width, x1 = -1, y0 = height, y1 = -1
        rgba.pixels.withUnsafeBufferPointer { bytes in
            for y in 0..<height {
                let row = y * rgba.stride
                for x in 0..<width where bytes[row + x * 4 + 3] >= 32 {
                    x0 = min(x0, x); x1 = max(x1, x)
                    y0 = min(y0, y); y1 = max(y1, y)
                }
            }
        }
        guard x0 <= x1 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    func cropped(to rect: CGRect) -> PixelBuffer? {
        guard let part = gdk_pixbuf_new_subpixbuf(pixbuf, Int32(rect.minX), Int32(rect.minY), Int32(rect.width), Int32(rect.height))
        else { return nil }
        defer { g_object_unref(UnsafeMutableRawPointer(part)) }
        return gdk_pixbuf_copy(part).map(PixelBuffer.init(owning:))
    }

    func png() -> Data? {
        var buffer: UnsafeMutablePointer<gchar>?
        var size: gsize = 0
        var error: UnsafeMutablePointer<GError>?
        guard gdk_pixbuf_save_to_bufferv(pixbuf, &buffer, &size, "png", nil, nil, &error) != 0, let buffer else {
            if let error { g_error_free(error) }
            return nil
        }
        defer { g_free(buffer) }
        return Data(bytes: buffer, count: Int(size))
    }

    private func copy() -> PixelBuffer? { gdk_pixbuf_copy(pixbuf).map(PixelBuffer.init(owning:)) }

    /// The pixels as 8-bit RGBA rows, or nil for an opaque image.
    private func rgba() -> (pixels: [UInt8], stride: Int)? {
        guard gdk_pixbuf_get_has_alpha(pixbuf) != 0, gdk_pixbuf_get_n_channels(pixbuf) == 4,
              gdk_pixbuf_get_bits_per_sample(pixbuf) == 8, let start = gdk_pixbuf_read_pixels(pixbuf) else { return nil }
        let stride = Int(gdk_pixbuf_get_rowstride(pixbuf))
        let length = Int(gdk_pixbuf_get_byte_length(pixbuf))
        return (Array(UnsafeBufferPointer(start: start, count: length)), stride)
    }
}
#endif
