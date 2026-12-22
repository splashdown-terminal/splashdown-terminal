// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Splashdown",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Splashdown", targets: ["SplashdownApp"]),
        .executable(name: "splashdownctl", targets: ["SplashdownCLI"]),
        .library(name: "SplashdownCore", targets: ["SplashdownCore"]),
    ],
    dependencies: [
        .package(path: "Vendor/SwiftTerm"),
    ],
    targets: [
        .target(name: "CSplashdownPTY"),
        .target(name: "SplashdownCore"),
        .target(
            name: "SplashdownDaemonKit",
            dependencies: ["SplashdownCore", "CSplashdownPTY", .product(name: "SwiftTerm", package: "SwiftTerm")],
            linkerSettings: [.linkedLibrary("bsm")] // reads the kernel's audit tokens (Access.swift)
        ),
        .executableTarget(name: "SplashdownCLI", dependencies: ["SplashdownCore", "SplashdownDaemonKit"]),
        .target(
            name: "SplashdownUI",
            dependencies: ["SplashdownCore", "SplashdownDaemonKit", .product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        .executableTarget(name: "SplashdownApp", dependencies: ["SplashdownUI", "SplashdownCore"]),
        .testTarget(name: "SplashdownCoreTests", dependencies: ["SplashdownCore"]),
        .testTarget(name: "SplashdownDaemonTests", dependencies: ["SplashdownDaemonKit", "SplashdownCore"]),
        .testTarget(name: "SplashdownUITests", dependencies: ["SplashdownUI", "SplashdownCore", "SplashdownDaemonKit"]),
    ],
    swiftLanguageModes: [.v5]
)
