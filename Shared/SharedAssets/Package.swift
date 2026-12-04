// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SharedAssets",
    platforms: [
        .iOS(.v17),
        .macOS(.v15),
        .tvOS(.v17)
    ],
    products: [
        .library(
            name: "SharedAssets",
            targets: ["SharedAssets"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/kubai087/kubai-icons-swift", from: "0.21.0")
    ],
    targets: [
        .target(
            name: "SharedAssets",
            dependencies: [
                .product(name: "KubaiIcons", package: "kubai-icons-swift")
            ],
            resources: [
                .process("Resources")
            ]
        )
    ]
)
