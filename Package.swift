// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "JoshBox",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "JoshBox", targets: ["JoshBox"]),
        .executable(name: "OMBUsageMonitor", targets: ["OMBUsageMonitor"])
    ],
    targets: [
        .target(
            name: "JoshBoxAudience",
            path: "Sources/JoshBoxAudience"
        ),
        .executableTarget(
            name: "JoshBox",
            dependencies: ["JoshBoxAudience"],
            path: "Sources/JoshBox",
            exclude: ["apps-mac.json"]  // Mac 推荐应用清单正本，打包脚本复制进 .app，不参与编译
        ),
        .target(
            name: "OMBUsageMonitorCore",
            path: "Sources/OMBUsageMonitorCore"
        ),
        .executableTarget(
            name: "OMBUsageMonitor",
            dependencies: ["OMBUsageMonitorCore"],
            path: "Sources/OMBUsageMonitor"
        ),
        .testTarget(
            name: "OMBUsageMonitorTests",
            dependencies: ["OMBUsageMonitorCore"],
            path: "Tests/OMBUsageMonitorTests"
        ),
        .testTarget(
            name: "JoshBoxCatalogTests",
            dependencies: ["JoshBox"],
            path: "Tests/JoshBoxCatalogTests"
        ),
        .testTarget(
            name: "JoshBoxAudienceTests",
            dependencies: ["JoshBoxAudience"],
            path: "Tests/JoshBoxAudienceTests"
        )
    ]
)
