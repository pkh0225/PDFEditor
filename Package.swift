// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PDFEditor",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PDFEditor",
            path: "Sources/PDFEditor"
        ),
        .testTarget(
            name: "PDFEditorTests",
            dependencies: ["PDFEditor"],
            path: "Tests/PDFEditorTests"
        )
    ]
)
