// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MacMediaCenter",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MMCProtocol", targets: ["MMCProtocol"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
    ],
    targets: [
        .target(
            name: "MMCProtocol",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")]
        ),
        .testTarget(
            name: "MMCProtocolTests",
            dependencies: [
                "MMCProtocol",
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
    ]
)
