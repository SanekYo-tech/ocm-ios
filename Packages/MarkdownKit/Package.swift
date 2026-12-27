// swift-tools-version:5.9
import PackageDescription

// Blocks of a Markdown text, read the way a chat answer is written: the author's line
// breaks are kept, lists keep their nesting, tables stay tables.
//
// Stage 1 (this package as it stands) reads the block structure of CommonMark 0.31.2
// and the GFM block extensions; stage 2 will add the inline formatting.
let package = Package(
    name: "MarkdownKit",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "MarkdownKit", targets: ["MarkdownKit"])
    ],
    targets: [
        .target(name: "MarkdownKit"),
        .testTarget(
            name: "MarkdownKitTests",
            dependencies: ["MarkdownKit"],
            resources: [.copy("Fixtures")]
        )
    ]
)
