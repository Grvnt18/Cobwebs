// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "Cobwebs",
    // Matches the app (project.yml): App Intents need iOS 16 and macOS 13.
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "OlleeProtocol", targets: ["OlleeProtocol"]),
        // App Intents, so Shortcuts automations can push notifications.
        // Compiles to nothing where the AppIntents framework is unavailable.
        .library(name: "CobwebsIntents", targets: ["CobwebsIntents"]),
        // CoreBluetooth transport. Compiles to nothing off Apple platforms,
        // so `swift test` still works on Linux.
        .library(name: "OlleeBluetooth", targets: ["OlleeBluetooth"])
    ],
    targets: [
        .target(name: "OlleeProtocol"),
        .target(name: "CobwebsIntents", dependencies: ["OlleeProtocol"]),
        .target(name: "OlleeBluetooth", dependencies: ["OlleeProtocol"]),
        .testTarget(name: "OlleeProtocolTests", dependencies: ["OlleeProtocol"])
    ]
)
