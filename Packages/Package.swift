// swift-tools-version: 6.0
import PackageDescription

// SwiftPM 没有暴露「严格并发级别」的标准 API，`-strict-concurrency=targeted` 只能通过 unsafeFlags 声明。
// 本包仅作为本地路径依赖使用（Xcode 工程与 xtool 均已验证），若将来改为版本化远程依赖，
// SwiftPM 会拒绝带 unsafeFlags 的包，届时需改为在消费方工程设置里统一开启。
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
        // 注意：Readium 版本必须与仓库根 `project.yml` 中 `packages.Readium.exactVersion` 保持完全一致（CI 缓存键已同时纳入本文件）。
        .package(url: "https://github.com/readium/swift-toolkit", exact: "3.11.1"),
        .package(url: "https://github.com/kishikawakatsumi/SMBClient", exact: "0.3.1"),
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
        .target(
            name: "RemoteSources",
            dependencies: [
                "InterLineCore",
                .product(name: "SMBClient", package: "SMBClient"),
            ],
            swiftSettings: strictConcurrency
        ),
    ],
    swiftLanguageModes: [.v5]
)
