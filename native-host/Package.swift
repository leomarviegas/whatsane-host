// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "whatsane-host",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Pinned exactly: this binary handles voice audio, so upgrades are deliberate.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0"),
    ],
    targets: [
        .target(name: "WhatsANEHostCore"),
        .executableTarget(
            name: "whatsane-host",
            dependencies: [
                "WhatsANEHostCore",
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
            ]
        ),
        .testTarget(name: "WhatsANEHostCoreTests", dependencies: ["WhatsANEHostCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
