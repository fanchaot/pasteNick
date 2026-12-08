// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "pasteNick",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "pasteNick", targets: ["pasteNick"])],
    targets: [
        .executableTarget(name: "pasteNick"),
        .testTarget(name: "PasteNickTests", dependencies: ["pasteNick"]),
    ]
)
