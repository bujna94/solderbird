// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "evals",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../../Packages/PCBKit"),
    ],
    targets: [
        .executableTarget(
            name: "evals",
            dependencies: [
                .product(name: "PCBCore", package: "PCBKit"),
                .product(name: "PCBLibrary", package: "PCBKit"),
                .product(name: "PCBRules", package: "PCBKit"),
                .product(name: "PCBAI", package: "PCBKit"),
                .product(name: "PCBClaudeCode", package: "PCBKit"),
            ]
        ),
    ]
)
