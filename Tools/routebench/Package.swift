// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "routebench",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../../Packages/PCBKit"),
    ],
    targets: [
        .executableTarget(
            name: "routebench",
            dependencies: [
                .product(name: "PCBCore", package: "PCBKit"),
                .product(name: "PCBRoute", package: "PCBKit"),
                .product(name: "PCBRules", package: "PCBKit"),
            ]
        ),
    ]
)
