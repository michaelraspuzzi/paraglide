// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Paraglide", platforms: [.macOS("26.0")],
    targets: [
        .target(name: "ParaglideCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Paraglide", dependencies: ["ParaglideCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "ParaglideTests", dependencies: ["ParaglideCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
