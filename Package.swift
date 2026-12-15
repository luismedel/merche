// swift-tools-version:5.9
// Builds Merche for Linux: the shared models, networking and app state from Merche/,
// the GTK interface in Linux/App and the tests that don't need SwiftUI.
// The macOS app is built from Merche.xcodeproj, which is generated from project.yml;
// this package doesn't build on macOS.
import PackageDescription

// Files from Merche/ that hold the models, networking and app state.
// SwiftUI views stay out of this list.
let sharedSources = [
    "AccountProfile", "AppIdentifiers", "CommandCatalog", "CommandGraphics", "CommandOptions", "CommandSchedule",
    "ConsumptionDetails", "EnumValues", "GarageStore", "ImageCache", "JSONValue", "Language",
    "LevelColor", "MeasurementUnit", "MercedesID", "MercedesKeychain", "MercedesService", "MercedesSignIn", "Models",
    "Openings", "RequestLog", "Response418", "ServiceSnapshot", "SignalExplorer", "SignalPresentation",
    "TelemetryCards", "TelemetryDuration", "TelemetryHistory", "Telemetry", "TelemetryTime",
    "VehicleBattery", "VehicleCards", "VehicleCommand", "VehicleControls", "VehicleDetails", "VehicleFamily", "VehicleImage",
    "ZoneTemperatures",
].map { "Merche/\($0).swift" }

let package = Package(
    name: "Merche",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Merche", targets: ["Merche"]),
        .executable(name: "merche", targets: ["MercheLinux"]),
    ],
    targets: [
        // Linux system libraries that replace SQLite3, CryptoKit, the Keychain and ImageIO.
        .systemLibrary(name: "CSQLite", path: "Linux/CSQLite"),
        .systemLibrary(name: "COpenSSL", path: "Linux/COpenSSL"),
        .systemLibrary(name: "CSecret", path: "Linux/CSecret", pkgConfig: "libsecret-1",
                       providers: [.yum(["libsecret-devel"]), .apt(["libsecret-1-dev"])]),
        .systemLibrary(name: "CArchive", path: "Linux/CArchive", pkgConfig: "libarchive",
                       providers: [.yum(["libarchive-devel"]), .apt(["libarchive-dev"])]),
        // The Linux interface: GTK 4, libadwaita and WebKitGTK for sign-in.
        .systemLibrary(name: "CAdwaita", path: "Linux/CAdwaita", pkgConfig: "libadwaita-1",
                       providers: [.yum(["libadwaita-devel"]), .apt(["libadwaita-1-dev"])]),
        .systemLibrary(name: "CWebKit", path: "Linux/CWebKit", pkgConfig: "webkitgtk-6.0",
                       providers: [.yum(["webkitgtk6.0-devel"]), .apt(["libwebkitgtk-6.0-dev"])]),
        // The live channel's WebSocket: Ubuntu's libcurl, which Foundation uses, has no WebSocket support.
        .systemLibrary(name: "CSoup", path: "Linux/CSoup", pkgConfig: "libsoup-3.0",
                       providers: [.yum(["libsoup3-devel"]), .apt(["libsoup-3.0-dev"])]),
        .systemLibrary(name: "CGdkPixbuf", path: "Linux/CGdkPixbuf", pkgConfig: "gdk-pixbuf-2.0",
                       providers: [.yum(["gdk-pixbuf2-devel"]), .apt(["libgdk-pixbuf-2.0-dev"])]),
        .target(
            name: "Merche",
            dependencies: [
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
                .target(name: "COpenSSL", condition: .when(platforms: [.linux])),
                .target(name: "CSecret", condition: .when(platforms: [.linux])),
                .target(name: "CGdkPixbuf", condition: .when(platforms: [.linux])),
                .target(name: "CArchive", condition: .when(platforms: [.linux])),
                .target(name: "CSoup", condition: .when(platforms: [.linux])),
                .target(name: "CAdwaita", condition: .when(platforms: [.linux])),
                .target(name: "CWebKit", condition: .when(platforms: [.linux])),
            ],
            path: ".",
            // Linux/App holds the GTK interface. It shares this module so it can use
            // the app's internal types without making them public.
            sources: sharedSources + ["Linux/Shims", "Linux/App"],
            resources: [
                .copy("Merche/Schema.json"), .copy("Merche/TelemetryNames.json"), .copy("Merche/TelemetryValues.json"),
                .copy("Merche/ca.lproj"), .copy("Merche/de.lproj"), .copy("Merche/en.lproj"),
                .copy("Merche/es.lproj"), .copy("Merche/fr.lproj"), .copy("Merche/pt.lproj"),
                // Artwork for the Linux interface. See NOTICE: it isn't covered by the GPL.
                .copy("Merche/Assets.xcassets"),
            ]
        ),
        .executableTarget(name: "MercheLinux", dependencies: ["Merche"], path: "Linux/Main"),
        // Tests that only use the shared code, so they also run on Linux.
        // Tests for SwiftUI views run in Xcode.
        .testTarget(
            name: "MercheTests",
            dependencies: ["Merche"],
            path: "Tests",
            sources: ["AccountTests.swift", "GarageTests.swift", "LinuxTests.swift", "HistoryTests.swift", "IdentityTests.swift", "LinuxChannelTests.swift", "ProfileTests.swift",
                      "SnapshotTests.swift", "StorageCompatibilityTests.swift"],
            resources: [.copy("Sample Garage.json"), .copy("telemetry.pb")]
        ),
    ]
)
