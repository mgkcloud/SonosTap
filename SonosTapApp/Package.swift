// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SonosTap",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SonosTap",
            path: "Sources/SonosTap",
            resources: [.copy("../../Resources")]
        )
    ]
)
