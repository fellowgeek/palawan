// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Palawan",
    platforms: [.macOS(.v13), .tvOS(.v16)],
    products: [
        .library(name: "PalawanScenery", targets: ["CoastCore", "CoastRenderer"]),
        .library(name: "PalawanKit", targets: ["CoastCore", "CoastRenderer", "CoastCommands"]),
        .executable(name: "Palawan", targets: ["Palawan"]),
        .executable(name: "palawan-cli", targets: ["PalawanCLI"])
    ],
    targets: [
        .target(name: "CoastCore", resources: [
            .copy("Resources/CliffHeight.r8"), .copy("Resources/JointHeight.r8"), .copy("Resources/FluteHeight.r8"),
            .copy("Resources/TreeDepth.bin"), .copy("Resources/Outcrop.mesh")
        ]),
        .target(name: "CoastRenderer", dependencies: ["CoastCore"], resources: [
            .copy("Shaders/Coast.metal"), .copy("Materials")
        ]),
        .target(name: "CoastCommands", dependencies: ["CoastCore", "CoastRenderer"]),
        .executableTarget(name: "Palawan", dependencies: ["CoastCore", "CoastRenderer", "CoastCommands"]),
        .executableTarget(name: "PalawanCLI", dependencies: ["CoastCommands"]),
        .testTarget(name: "CoastCommandsTests", dependencies: ["CoastCommands"]),
        .testTarget(name: "CoastCoreTests", dependencies: ["CoastCore"]),
        .testTarget(name: "CoastRendererTests", dependencies: ["CoastRenderer"])
    ]
)
