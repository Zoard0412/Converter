// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Converter",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Converter",
            path: "Sources/Converter"
        )
    ]
)
