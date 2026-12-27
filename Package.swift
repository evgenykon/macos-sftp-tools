// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SftpTools",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SftpTools",
            path: "Sources/SftpTools"
        )
    ]
)
