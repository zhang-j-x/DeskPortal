// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DeskPortal",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "DeskPortalCore", targets: ["DeskPortalCore"]),
        .executable(name: "DeskPortal", targets: ["DeskPortal"])
    ],
    targets: [
        .target(
            name: "DeskPortalCore",
            path: "Sources/DeskPortalCore"
        ),
        .executableTarget(
            name: "DeskPortal",
            dependencies: ["DeskPortalCore"],
            path: "Sources/DeskPortal"
        ),
        .testTarget(
            name: "DeskPortalCoreTests",
            dependencies: ["DeskPortalCore"],
            path: "Tests/DeskPortalCoreTests"
        )
    ]
)
