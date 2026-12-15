#if !canImport(SwiftUI)
/// The colour values the shared models use. The Linux interface converts
/// them to CSS. SwiftUI's `Color` replaces this type on macOS.
struct Color: Equatable, Hashable {
    let red: Double
    let green: Double
    let blue: Double
    let opacity: Double

    init(red: Double, green: Double, blue: Double, opacity: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    // Approximations of macOS system colours in light mode.
    static let red = Color(red: 1, green: 0.231, blue: 0.188)
    static let orange = Color(red: 1, green: 0.584, blue: 0)
    static let yellow = Color(red: 1, green: 0.8, blue: 0)
    static let green = Color(red: 0.204, green: 0.78, blue: 0.349)
    static let blue = Color(red: 0, green: 0.478, blue: 1)
    static let gray = Color(red: 0.557, green: 0.557, blue: 0.576)

    func opacity(_ value: Double) -> Color { Color(red: red, green: green, blue: blue, opacity: opacity * value) }

    /// A CSS `rgba()` value for GTK style sheets.
    var css: String {
        func channel(_ value: Double) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return "rgba(\(channel(red)), \(channel(green)), \(channel(blue)), \(opacity))"
    }
}
#endif
