// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MotionPlayer",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "MotionPlayer", targets: ["MotionPlayer"])],
    targets: [
        .executableTarget(name: "MotionPlayer", path: "Sources/MotionPlayer")
    ]
)
