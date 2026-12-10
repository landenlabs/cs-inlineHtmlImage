// swift-tools-version: 6.0
import PackageDescription

// macOS only: image work uses Apple's ImageIO / CoreGraphics.
let package = Package(
    name: "InlineHtmlImages",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "inlinehtmlimages", targets: ["inlinehtmlimages"]),
    ],
    targets: [
        .target(name: "InlineHtmlImagesCore"),
        .executableTarget(name: "inlinehtmlimages", dependencies: ["InlineHtmlImagesCore"]),
        .testTarget(name: "InlineHtmlImagesTests", dependencies: ["InlineHtmlImagesCore"]),
    ]
)
