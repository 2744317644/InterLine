// swift-tools-version: 6.0
import PackageDescription

let strictConcurrency = [SwiftSetting.unsafeFlags(["-strict-concurrency=targeted"])]

let package = Package(
    name: "InterLinePackages",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "InterLineCore", targets: ["InterLineCore"]),
        .library(name: "CurlEngine", targets: ["CurlEngine"]),
        .library(name: "EpubFeature", targets: ["EpubFeature"]),
        .library(name: "ComicFeature", targets: ["ComicFeature"]),
        .library(name: "RemoteSources", targets: ["RemoteSources"]),
    ],
    dependencies: [
        .package(url: "https://github.com/readium/swift-toolkit", exact: "3.11.1"),
    ],
    targets: [
        .target(name: "InterLineCore", swiftSettings: strictConcurrency),
        .target(name: "CurlEngine", dependencies: ["InterLineCore"], swiftSettings: strictConcurrency),
        .target(
            name: "EpubFeature",
            dependencies: [
                "InterLineCore",
                "CurlEngine",
                .product(name: "ReadiumShared", package: "swift-toolkit"),
                .product(name: "ReadiumStreamer", package: "swift-toolkit"),
                .product(name: "ReadiumNavigator", package: "swift-toolkit"),
            ],
            resources: [.process("Resources")],
            swiftSettings: strictConcurrency
        ),
        .target(name: "ComicFeature", dependencies: ["InterLineCore", "CurlEngine"], swiftSettings: strictConcurrency),
        .target(name: "RemoteSources", dependencies: ["InterLineCore"], swiftSettings: strictConcurrency),
    ],
    swiftLanguageModes: [.v5]
)
