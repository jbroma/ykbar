// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ykbar",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "ykbar", targets: ["YKBar"])],
    targets: [
        .target(name: "YKBarCore"),
        .executableTarget(
            name: "YKBar",
            dependencies: ["YKBarCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "YKBarCoreTests", dependencies: ["YKBarCore"]),
    ]
)
