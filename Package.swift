// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Giftunnel",
    platforms: [.macOS(.v15)],
    targets: [
        // What giftunnel-askpass needs, kept apart so the helper does not embed the core.
        .target(
            name: "GiftunnelAskpassKit"
        ),
        .target(
            name: "GiftunnelCore",
            dependencies: ["GiftunnelAskpassKit"]
        ),
        .executableTarget(
            name: "Giftunnel",
            dependencies: ["GiftunnelCore"]
        ),
        .executableTarget(
            name: "giftunnel-askpass",
            dependencies: ["GiftunnelAskpassKit"]
        ),
        .testTarget(
            name: "GiftunnelCoreTests",
            dependencies: ["GiftunnelCore", "GiftunnelAskpassKit"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
