// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PS5OS",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "PS5OS", targets: ["PS5OS"])
    ],
    targets: [
        .executableTarget(
            name: "PS5OS",
            path: "Sources/PS5OS",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("GameController"),
                .linkedFramework("CoreHaptics"),
                .linkedFramework("IOKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
