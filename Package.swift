// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Lunette",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/ejbills/mediaremote-adapter.git", branch: "master"),
        .package(url: "https://github.com/Lakr233/SkyLightWindow", from: "1.0.0")
    ],
    targets: [
        .executableTarget(
            name: "Lunette",
            dependencies: [
                .product(name: "MediaRemoteAdapter", package: "mediaremote-adapter"),
                .product(name: "SkyLightWindow", package: "SkyLightWindow")
            ],
            path: "Sources/Oriel",
            exclude: [
                "Features/CalendarWidget/INTEGRATION.md",
                "Features/HUD/INTEGRATION.md",
                "Features/Media/INTEGRATION.md",
                "Features/Mirror/INTEGRATION.md",
                "Features/Notes/INTEGRATION.md",
                "Features/Shelf/INTEGRATION.md",
                "Features/ShortcutsRunner/INTEGRATION.md",
                "Features/SystemEvents/INTEGRATION.md",
                "Features/Timers/INTEGRATION.md",
                "Features/Todos/INTEGRATION.md"
            ],
            resources: [
                .copy("Resources/Adapters")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(name: "LunetteTests", dependencies: ["Lunette"])
    ]
)
