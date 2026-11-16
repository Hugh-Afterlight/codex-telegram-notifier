// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CodexTelegramNotifier",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "TaskMonitorCore", targets: ["TaskMonitorCore"]),
        .executable(
            name: "codex-personal-notifier-helper",
            targets: ["PersonalNotifierHelper"]
        ),
        .executable(
            name: "antigravity-personal-notifier-helper",
            targets: ["AntigravityNotifierHelper"]
        ),
    ],
    targets: [
        .target(
            name: "TaskMonitorCore",
            linkerSettings: [
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "PersonalNotifierHelper",
            dependencies: ["TaskMonitorCore"]
        ),
        .executableTarget(
            name: "AntigravityNotifierHelper",
            dependencies: ["TaskMonitorCore"]
        ),
        .testTarget(
            name: "PersonalNotifierTests",
            dependencies: ["TaskMonitorCore"]
        )
    ]
)
