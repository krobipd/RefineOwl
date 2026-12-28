// swift-tools-version: 6.0
// RefineOwl als Mac-App: Ablauf als Bibliothek (VTCore) + Kommandozeile (vtk) +
// Kodierkern (vtenc, Hilfsprozess).
import PackageDescription

let package = Package(
    name: "RefineOwl",
    platforms: [.macOS("26.0")],   // Apples Rauschfilter (VTTemporalNoiseFilter) gibt es erst ab macOS 26
    products: [
        .executable(name: "vtk", targets: ["vtk"]),
        .executable(name: "vtenc", targets: ["vtenc"]),
        .executable(name: "RefineOwl", targets: ["VTKodierenApp"]),
        .executable(name: "vtvorschau", targets: ["vtvorschau"]),
        .library(name: "VTCore", targets: ["VTCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),   // Updates, nur in der App
    ],
    targets: [
        .target(name: "VTCore", path: "Sources/VTCore"),
        .target(name: "VTOberflaeche", dependencies: ["VTCore"], path: "Sources/VTOberflaeche"),
        .executableTarget(name: "vtenc", path: "Sources/vtenc", swiftSettings: [.swiftLanguageMode(.v6)]),
        .executableTarget(name: "vtk", dependencies: ["VTCore"], path: "Sources/vtk"),
        .executableTarget(name: "VTKodierenApp", dependencies: ["VTOberflaeche", .product(name: "Sparkle", package: "Sparkle")], path: "Sources/VTKodierenApp",
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // Entwicklerwerkzeug: rendert die Ansichten mit Beispieldaten als PNG (Layout-Pruefung ohne Bildschirm)
        .executableTarget(name: "vtvorschau", dependencies: ["VTOberflaeche"], path: "Sources/vtvorschau"),
    ],
    swiftLanguageModes: [.v5]
)
