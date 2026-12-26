// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DeskPortal",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "DeskPortal", targets: ["DeskPortal"])
    ],
    targets: [
        .executableTarget(
            name: "DeskPortal",
            path: "Sources/DeskPortal"
        )
    ]
)
