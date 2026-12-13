// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacMediaCenter",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MMCProtocol", targets: ["MMCProtocol"]),
        .library(name: "MMCServer", targets: ["MMCServer"]),
        .library(name: "MMCHome", targets: ["MMCHome"]),
        .library(name: "MMCUpdate", targets: ["MMCUpdate"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.3"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.8"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.2"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
    ],
    targets: [
        .target(
            name: "MMCProtocol",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")]
        ),
        .target(
            name: "MMCServer",
            dependencies: [
                "MMCProtocol",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .target(
            name: "MMCHome",
            dependencies: ["MMCProtocol"],
            // Copied as they are: the web UI keeps its folders, and needs no build step.
            resources: [
                .copy("Resources/ui"), .copy("Resources/services.json"), .copy("Resources/jellyfin"),
                .copy("Resources/navigation"),
            ]
        ),
        // Updates (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md): portable, so that Linux tests
        // them.
        .target(
            name: "MMCUpdate",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")]
        ),
        .executableTarget(
            name: "mmc-release",
            dependencies: ["MMCUpdate", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .target(
            name: "MMCHomeServer",
            dependencies: [
                "MMCHome",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ]
        ),
        .executableTarget(
            name: "mmc-sim",
            dependencies: [
                "MMCProtocol",
                "MMCServer",
                "MMCHome",
                "MMCHomeServer",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "MMCProtocolTests",
            dependencies: [
                "MMCProtocol",
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .testTarget(
            name: "MMCServerTests",
            dependencies: [
                "MMCServer",
                "MMCProtocol",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "X509", package: "swift-certificates"),
            ]
        ),
        .testTarget(
            name: "MMCHomeTests",
            dependencies: [
                "MMCHome",
                "MMCHomeServer",
                "MMCProtocol",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "MMCUpdateTests",
            dependencies: ["MMCUpdate"]
        ),
        .testTarget(
            name: "MMCReleaseTests",
            dependencies: [
                "mmc-release",
                "MMCUpdate",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "MMCSimTests",
            dependencies: ["mmc-sim", "MMCProtocol", "MMCServer", "MMCHome"]
        ),
    ]
)

// The Mac app (docs/superpowers/specs/2026-12-09-mac-app-shell-design.md). It needs AppKit and WebKit, so it is declared
// only when this manifest is read on macOS: Linux builds and tests everything else, as before.
#if os(macOS)
    package.products.append(.executable(name: "MacMediaCenter", targets: ["MacMediaCenter"]))
    package.targets += [
        .target(name: "MMCMac", dependencies: ["MMCHome", "MMCProtocol", "MMCServer", "MMCUpdate"]),
        .executableTarget(name: "MacMediaCenter", dependencies: ["MMCMac"]),
        .testTarget(name: "MMCMacTests", dependencies: ["MMCMac", "MMCHome", "MMCProtocol", "MMCServer", "MMCUpdate"]),
    ]
#endif
