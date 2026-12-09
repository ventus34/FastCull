// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FastCull",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "FastCull", targets: ["FastCull"])
    ],
    targets: [
        .executableTarget(
            name: "FastCull",
            path: "FastCull",
            exclude: ["Resources"]
        ),
        .testTarget(
            name: "FastCullTests",
            dependencies: ["FastCull"],
            path: "Tests/FastCullTests",
            resources: [.copy("Fixtures/SyntheticPreview.dng")]
        )
    ]
)
