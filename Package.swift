// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "IDDRoute",
    platforms: [
        .macOS(.v14),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .executableTarget(
            name: "IDDRoute",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "IDDRouteTests",
            dependencies: ["IDDRoute"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
