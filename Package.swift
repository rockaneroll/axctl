// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "axctl",
    platforms: [.macOS(.v12)],
    products: [
        .executable(name: "axctl", targets: ["axctl"])
    ],
    targets: [
        .executableTarget(
            name: "axctl",
            path: "Sources/axctl"
        )
    ]
)
