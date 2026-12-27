// swift-tools-version:5.9
import PackageDescription

// The shell language itself: the grammar of bash, its expansions and its builtins,
// written so that it can be run and compared against the real bash on Linux.
let package = Package(
    name: "BashCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "BashCore", targets: ["BashCore"])
    ],
    targets: [
        .target(name: "BashCore"),
        .testTarget(name: "BashCoreTests", dependencies: ["BashCore"])
    ]
)
