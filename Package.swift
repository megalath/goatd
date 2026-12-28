// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Goatd",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Goatd", targets: ["Goatd"]),
        .library(name: "GoatdCore", targets: ["GoatdCore"]),
    ],
    targets: [
        .target(
            name: "GoatdCore",
            path: "Sources/GoatdCore"
        ),
        .executableTarget(
            name: "Goatd",
            dependencies: ["GoatdCore"],
            path: "Sources/Goatd"
        ),
        .executableTarget(
            name: "GoatdCoreChecks",
            dependencies: ["GoatdCore"],
            path: "Tests/GoatdCoreChecks"
        ),
    ],
    swiftLanguageModes: [.v5]
)
