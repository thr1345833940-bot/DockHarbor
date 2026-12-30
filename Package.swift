// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DockHarbor",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "DockHarbor", targets: ["DockHarbor"]),
        .library(name: "DockPrefsKit", targets: ["DockPrefsKit"]),
        .library(name: "TrashKit", targets: ["TrashKit"]),
        .library(name: "HarborToolboxKit", targets: ["HarborToolboxKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "DockHarbor",
            dependencies: [
                "DockPrefsKit",
                "TrashKit",
                "HarborToolboxKit",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/DockHarbor"
        ),
        .target(name: "DockPrefsKit", path: "Sources/DockPrefsKit"),
        .target(name: "TrashKit", path: "Sources/TrashKit"),
        .target(name: "HarborToolboxKit"),
        .testTarget(name: "HarborToolboxKitTests", dependencies: ["HarborToolboxKit"]),
        .testTarget(name: "DockHarborTests", dependencies: ["DockHarbor"], path: "Tests/DockHarborTests"),
        .testTarget(name: "DockPrefsKitTests", dependencies: ["DockPrefsKit"], path: "Tests/DockPrefsKitTests"),
        .testTarget(name: "TrashKitTests", dependencies: ["TrashKit"], path: "Tests/TrashKitTests"),
    ]
)
