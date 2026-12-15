#if os(Linux)
import CAdwaita
import Foundation

/// Loads the app's artwork from Merche/Assets.xcassets, which SwiftPM copies
/// into the resource bundle. Template images (the line icons) become symbolic
/// icons, so GTK tints them with the text colour as macOS does. Other images
/// load as textures, using the `oscuro` variant in dark mode.
@MainActor
enum Assets {
    private static let catalog = Bundle.resources.url(forResource: "Assets", withExtension: "xcassets")
    private static var textures: [String: OpaquePointer] = [:]

    /// Copies each template SVG into the icon cache as `merche-<name>-symbolic.svg`
    /// and adds that folder to the icon theme.
    static func installIcons() {
        guard let catalog, let display = gdk_display_get_default() else { return }
        let folder = URL.cachesDirectory.appending(path: "Merche/Iconos", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sets = (try? FileManager.default.contentsOfDirectory(at: catalog, includingPropertiesForKeys: nil)) ?? []
        for set in sets where set.pathExtension == "imageset" {
            let svg = set.appending(path: "imagen.svg")
            guard let contents = try? Data(contentsOf: set.appending(path: "Contents.json")),
                  String(decoding: contents, as: UTF8.self).contains("\"template\""),
                  let original = try? Data(contentsOf: svg) else { continue }
            let name = set.deletingPathExtension().lastPathComponent
            let target = folder.appending(path: iconName(ImageResource(name: name)) + ".svg")
            var data = original
            // GTK fills every path of a symbolic icon, which turns the star's stroked outer
            // circle into a disc. Draw that circle as a filled ring with the same geometry.
            if name == "MercedesStar" {
                let ring = "<path fill=\"#ffffff\" fill-rule=\"evenodd\" d=\"M31,54a23,23 0 1 1 46,0a23,23 0 1 1 -46,0Z"
                    + "M32,54a22,22 0 1 1 44,0a22,22 0 1 1 -44,0Z\"/>"
                var text = String(decoding: data, as: UTF8.self)
                if let start = text.range(of: "<path fill=\"none\""), let end = text.range(of: "/>", range: start.upperBound..<text.endIndex) {
                    text.replaceSubrange(start.lowerBound..<end.upperBound, with: ring)
                }
                data = Data(text.utf8)
            }
            if (try? Data(contentsOf: target)) != data { try? data.write(to: target, options: .atomic) }
        }
        gtk_icon_theme_add_search_path(gtk_icon_theme_get_for_display(display), folder.path)
    }

    static func iconName(_ resource: ImageResource) -> String { "merche-\(resource.name.lowercased())-symbolic" }

    /// A template image as a tinted icon.
    static func icon(_ resource: ImageResource, size: Int32, _ classes: [String] = []) -> Widget {
        let image = gtk_image_new_from_icon_name(iconName(resource))!
        gtk_image_set_pixel_size(cast(image), size)
        UI.style(image, classes)
        return image
    }

    static var isDark: Bool { adw_style_manager_get_dark(adw_style_manager_get_default()) != 0 }

    /// A full-colour image, in its dark variant when the interface is dark.
    static func texture(_ resource: ImageResource) -> OpaquePointer? {
        let dark = isDark
        let key = resource.name + (dark ? "/oscuro" : "")
        if let cached = textures[key] { return cached }
        guard let set = catalog?.appending(path: resource.name + ".imageset") else { return nil }
        let candidates = (dark ? ["oscuro.png"] : []) + ["imagen.png"]
        for file in candidates {
            var error: UnsafeMutablePointer<GError>?
            if let texture = gdk_texture_new_from_filename(set.appending(path: file).path, &error) {
                textures[key] = texture
                return texture
            }
            if let error { g_error_free(error) }
        }
        return nil
    }

    private static var pixbufs: [String: OpaquePointer] = [:]

    /// A full-colour image decoded for cairo drawing, in its dark variant when needed.
    static func pixbuf(_ resource: ImageResource) -> OpaquePointer? {
        guard let file = file(resource) else { return nil }
        if let cached = pixbufs[file.path] { return cached }
        var error: UnsafeMutablePointer<GError>?
        guard let pixbuf = gdk_pixbuf_new_from_file(file.path, &error) else {
            if let error { g_error_free(error) }
            return nil
        }
        pixbufs[file.path] = pixbuf
        return pixbuf
    }

    /// The image file for `resource`, in its dark variant when the interface is dark.
    static func file(_ resource: ImageResource) -> URL? {
        guard let set = catalog?.appending(path: resource.name + ".imageset") else { return nil }
        return ((isDark ? ["oscuro.png"] : []) + ["imagen.png"]).map { set.appending(path: $0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static var backgroundClasses: Set<String> = []

    /// A CSS class that draws `resource` behind a widget at 18 % strength, fading out
    /// towards both sides, like the family background behind the vehicle band on macOS.
    static func backgroundClass(_ resource: ImageResource) -> String? {
        guard let file = file(resource) else { return nil }
        let name = "merche-bg-" + resource.name.lowercased() + (isDark ? "-oscuro" : "")
        if backgroundClasses.insert(name).inserted {
            let base = "@headerbar_bg_color"
            UI.loadStyles("""
                .\(name) {
                  background-image: linear-gradient(to right, \(base), alpha(\(base), 0) 30%, alpha(\(base), 0) 70%, \(base)),
                                    linear-gradient(alpha(\(base), 0.82), alpha(\(base), 0.82)),
                                    url("\(file.absoluteString)");
                  background-size: cover;
                  background-position: center;
                }
                """)
        }
        return name
    }

    static func picture(_ resource: ImageResource, fit: GtkContentFit = GTK_CONTENT_FIT_CONTAIN) -> Widget? {
        guard let texture = texture(resource) else { return nil }
        let picture = gtk_picture_new_for_paintable(cast(texture))!
        gtk_picture_set_content_fit(cast(picture), fit)
        return picture
    }
}
#endif
