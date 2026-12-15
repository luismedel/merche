import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(ImageIO)
import ImageIO
#endif

enum VehicleViewpoint: String {
    case exterior, topView = "cenital"
}

#if canImport(ImageIO)
struct TopViewLayer {
    let image: CGImage
    let frameRect: CGRect // Fraction of the body rectangle, including doors that extend past its bounds.
}

struct VehiclePhoto: Identifiable {
    let id: URL
    let view: VehicleViewpoint
    let original: Data
    let image: CGImage
    let mapSilhouette: CGImage?
    let topViewLayers: [String: TopViewLayer]
    let hasTransparency: Bool
    let orientation: Image.Orientation
    let pixels: CGSize

    init(id: URL, view: VehicleViewpoint, download: Data) throws {
        self.id = id
        self.view = view
        var components: [String: Data] = [:]
        if view == .topView, download.starts(with: [0x50, 0x4b, 0x03, 0x04]) {
            guard let parts = MGTopViewComponents(download, TopViewSilhouette.names), let base = parts["car"] else { throw AppError.formatError }
            components = parts
            original = base
        } else { original = download }
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw AppError.formatError }
        self.image = image
        if view == .topView, let base = TopViewSilhouette.thumbnail(source), let rect = TopViewSilhouette.outline(base) {
            mapSilhouette = base.cropping(to: rect)
            components.removeValue(forKey: "car")
            topViewLayers = components.compactMapValues { data in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil), let layer = TopViewSilhouette.thumbnail(source),
                      layer.width == base.width, layer.height == base.height,
                      let area = TopViewSilhouette.outline(layer), let image = layer.cropping(to: area) else { return nil }
                return TopViewLayer(image: image, frameRect: CGRect(x: (area.minX - rect.minX) / rect.width,
                    y: (area.minY - rect.minY) / rect.height, width: area.width / rect.width, height: area.height / rect.height))
            }
        } else { mapSilhouette = nil; topViewLayers = [:] }
        hasTransparency = Self.detectTransparency(in: image)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        switch exif {
        case 2: orientation = .upMirrored
        case 3: orientation = .down
        case 4: orientation = .downMirrored
        case 5: orientation = .leftMirrored
        case 6: orientation = .right
        case 7: orientation = .rightMirrored
        case 8: orientation = .left
        default: orientation = .up
        }
        pixels = (5...8).contains(exif) ? CGSize(width: image.height, height: image.width)
                                         : CGSize(width: image.width, height: image.height)
    }

    private static func detectTransparency(in image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let imageFormat = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: imageFormat),
              let data = context.data else { return false }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return stride(from: 3, to: context.bytesPerRow * image.height, by: 4).contains { bytes[$0] < 255 }
    }

    var representation: Image { Image(decorative: image, scale: 1, orientation: orientation) }
}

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

    static func thumbnail(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 512]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func trim(_ image: CGImage) -> CGImage? { outline(image).flatMap { image.cropping(to: $0) } }
    // Top-view archives may place the car on a square canvas with asymmetric margins.
    // Measure only visible pixels to center and scale the vehicle body.
    static func outline(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height
        let imageFormat = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: imageFormat),
              let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h {
            let row = bytes + y * ctx.bytesPerRow
            for x in 0..<w where row[x * 4 + 3] >= 32 {
                x0 = min(x0, x); x1 = max(x1, x)
                y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        guard x0 <= x1 else { return nil }
        return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
}
#endif

struct ImageReference: Decodable {
    let eTag: String?
    let imageKey: String?
    let url: String?
    let alternativeUrl: String?
}

extension URL {
    var isHTTPSImage: Bool {
        scheme?.lowercased() == "https" && host?.isEmpty == false && user == nil && password == nil
    }
}

struct ShowroomView {
    static let coverAngle = 40
    static let coverAngles = [coverAngle, 310]
    static let angles = Array(stride(from: 0, to: 360, by: 10))

    static func key(_ degrees: Int, imageFormat: String = "A27") -> String {
        String(format: "BE%03d-", degrees) + imageFormat
    }

    let degrees: Int
    let photo: VehiclePhoto

    static func distance(_ a: Int, _ b: Int) -> Int {
        let difference = abs(a - b) % 360
        return min(difference, 360 - difference)
    }

    // Dragging one header width turns the car once even if the catalog lacks some angles.
    static func angle(from start: Int, offset: CGFloat, width: CGFloat, availableAngles: [Int]) -> Int? {
        guard width > 0 else { return nil }
        let destination = start + Int((360 * offset / width).rounded())
        return availableAngles.min { distance($0, destination) < distance($1, destination) }
    }
}
