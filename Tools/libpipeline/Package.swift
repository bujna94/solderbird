// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "libpipeline",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../../Packages/PCBKit"),
    ],
    targets: [
        .executableTarget(
            name: "libpipeline",
            dependencies: [
                .product(name: "PCBCore", package: "PCBKit"),
                .product(name: "PCBLibrary", package: "PCBKit"),
            ]
        ),
    ]
)
