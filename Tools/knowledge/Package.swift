// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "knowledge",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../../Packages/PCBKit"),
    ],
    targets: [
        .executableTarget(
            name: "knowledge",
            dependencies: [
                .product(name: "PCBCore", package: "PCBKit"),
                .product(name: "PCBLibrary", package: "PCBKit"),
            ]
        ),
    ]
)
