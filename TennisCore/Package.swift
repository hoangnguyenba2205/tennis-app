// swift-tools-version: 5.9
import PackageDescription

// Phần tính toán thuần Swift, không phụ thuộc iOS, nên test được cả trên Linux.
let package = Package(
    name: "TennisCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "TennisCore", targets: ["TennisCore"])],
    targets: [
        .target(name: "TennisCore"),
        .executableTarget(name: "rallycut", dependencies: ["TennisCore"]),
        .testTarget(name: "TennisCoreTests", dependencies: ["TennisCore"]),
    ]
)
