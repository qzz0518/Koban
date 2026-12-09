// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Koban",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Koban", targets: ["KobanApp"]),
        .library(name: "KobanCore", targets: ["KobanCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.0"),
    ],
    targets: [
        .target(
            name: "KobanCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "KobanApp",
            dependencies: [
                "KobanCore",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "KobanCoreTests",
            dependencies: ["KobanCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
