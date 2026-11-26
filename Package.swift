// swift-tools-version:5.5
import PackageDescription

let package = Package(
    name: "Cobwebs",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "OlleeProtocol", targets: ["OlleeProtocol"])
    ],
    targets: [
        .target(name: "OlleeProtocol"),
        .testTarget(name: "OlleeProtocolTests", dependencies: ["OlleeProtocol"])
    ]
)
