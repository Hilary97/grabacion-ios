// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GrabacionKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "GrabacionCore", targets: ["GrabacionCore"])],
    targets: [
        .target(name: "GrabacionCore"),
        .testTarget(name: "GrabacionCoreTests", dependencies: ["GrabacionCore"]),
    ]
)
