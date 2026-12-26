// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Hover",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DiveKit", targets: ["DiveKit"]),
        .executable(name: "Hover", targets: ["Hover"]),
        .executable(name: "hover-bench", targets: ["HoverBench"]),
    ],
    targets: [
        // The same as in scripts/sparkle.sh.
        .binaryTarget(
            name: "Sparkle", url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"),
        .target(name: "DiveKit", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Hover", dependencies: ["DiveKit", "Sparkle"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "HoverBench", dependencies: ["DiveKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "DiveKitTests", dependencies: ["DiveKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)

#if os(Windows)
    // Sources/Windows gives the shared code the Apple modules it imports, over Win32.
    let system = ["ole32", "oleaut32", "uiautomationcore", "user32", "dwmapi", "version", "shlwapi", "shell32", "advapi32"]
    package.products = [.library(name: "MacCompat", targets: ["MacCompat"])]
    package.targets = [
        .target(name: "Carbon", path: "Sources/Windows/Carbon"),
        .target(
            name: "CHoverWin", path: "Sources/Windows/CHoverWin", cxxSettings: [.define("UNICODE"), .define("_UNICODE")],
            linkerSettings: system.map { .linkedLibrary($0) }),
        .target(
            name: "MacCompat", dependencies: ["Carbon", "CHoverWin"], path: "Sources/Windows/MacCompat", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "CompatCheck", dependencies: ["MacCompat"], path: "Tests/Windows/CompatCheck", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
    package.cxxLanguageStandard = .cxx20
#endif
