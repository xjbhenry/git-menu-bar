// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GitMenuBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "GitMenuBar", path: "Sources/GitMenuBar"),
        .testTarget(name: "GitMenuBarTests", dependencies: ["GitMenuBar"], path: "Tests/GitMenuBarTests"),
    ]
)
