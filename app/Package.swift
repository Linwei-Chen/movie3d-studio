// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Movie3DStudio",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Movie3DStudio", targets: ["Movie3DStudio"]),
        .library(name: "Movie3DCore", targets: ["Movie3DCore"]),
    ],
    targets: [
        .target(name: "Movie3DCore"),
        .executableTarget(name: "Movie3DStudio", dependencies: ["Movie3DCore"]),
        .testTarget(name: "Movie3DCoreTests", dependencies: ["Movie3DCore"]),
    ]
)
