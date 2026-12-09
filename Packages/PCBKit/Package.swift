// swift-tools-version: 6.2
import PackageDescription

// A browser build sets SIMPLEPCB_WASM: the web page serves the
// library files itself, and leaving the resources out keeps SwiftPM from
// generating a Bundle accessor, which would link all of Foundation.
let buildingForBrowser = Context.environment["SIMPLEPCB_WASM"] != nil
// The web app's AI server (Linux) sets SIMPLEPCB_SERVER: it reads the
// library from a folder beside it, without the 3D models.
let buildingForServer = Context.environment["SIMPLEPCB_SERVER"] != nil
let bundlesResources = !buildingForBrowser && !buildingForServer

let package = Package(
    name: "PCBKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "PCBCore", targets: ["PCBCore"]),
        .library(name: "PCBLibrary", targets: ["PCBLibrary"]),
        .library(name: "PCBImport", targets: ["PCBImport"]),
        .library(name: "PCBRules", targets: ["PCBRules"]),
        .library(name: "PCBExport", targets: ["PCBExport"]),
        .library(name: "PCBAI", targets: ["PCBAI"]),
        .library(name: "PCBRoute", targets: ["PCBRoute"]),
        .library(name: "PCBSchematic", targets: ["PCBSchematic"]),
        .library(name: "PCBClaudeCode", targets: ["PCBClaudeCode"]),
    ],
    targets: [
        .target(name: "PCBCore", dependencies: ["CClipper2"]),
        // Clipper2 (Boost Software License 1.0), vendored with a C API so Swift
        // imports it without C++ interop. See Sources/CClipper2/README.md.
        .target(
            name: "CClipper2",
            exclude: ["LICENSE", "README.md"],
            cxxSettings: [.headerSearchPath("clipper2/include")]
        ),
        // Apple's LZFSE decoder (BSD 3-Clause), for reading the library pack
        // in the browser build. See Sources/CLZFSE/README.md.
        .target(
            name: "CLZFSE",
            exclude: ["LICENSE", "README.md"],
            cSettings: [.headerSearchPath("include")]
        ),
        .target(
            name: "PCBLibrary",
            dependencies: ["PCBCore", .target(name: "CLZFSE", condition: .when(platforms: [.wasi, .linux]))],
            exclude: bundlesResources ? [] : ["Resources"],
            resources: bundlesResources ? [.copy("Resources")] : nil
        ),
        .target(name: "PCBImport", dependencies: ["PCBCore"]),
        .target(name: "PCBRules", dependencies: ["PCBCore"]),
        .target(name: "PCBExport", dependencies: ["PCBCore"]),
        .target(name: "PCBAI", dependencies: ["PCBCore", "PCBLibrary", "PCBRules", "PCBRoute"]),
        .target(name: "PCBRoute", dependencies: ["PCBCore"]),
        .target(name: "PCBSchematic", dependencies: ["PCBCore"]),
        // The AI stages through headless Claude Code (`claude -p`), on a
        // Claude subscription: for evals and the web app's AI server.
        .target(name: "PCBClaudeCode", dependencies: ["PCBAI", "PCBCore", "PCBLibrary"]),
        .testTarget(name: "PCBCoreTests", dependencies: ["PCBCore"]),
        .testTarget(name: "PCBLibraryTests", dependencies: ["PCBLibrary"], resources: [.copy("Fixtures")]),
        .testTarget(name: "PCBImportTests", dependencies: ["PCBImport"]),
        .testTarget(name: "PCBRulesTests", dependencies: ["PCBRules"]),
        .testTarget(name: "PCBExportTests", dependencies: ["PCBExport"]),
        .testTarget(name: "PCBAITests", dependencies: ["PCBAI"]),
        .testTarget(name: "PCBRouteTests", dependencies: ["PCBRoute", "PCBRules", "PCBLibrary"]),
        .testTarget(name: "PCBSchematicTests", dependencies: ["PCBSchematic", "PCBLibrary"], resources: [.copy("Fixtures")]),
    ],
    cxxLanguageStandard: .cxx17
)
