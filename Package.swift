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
        // SwiftPM takes the `@main` of the Windows app for the one of the Mac, even behind `#if`.
        .executableTarget(name: "Hover", dependencies: ["DiveKit", "Sparkle"], exclude: ["Windows"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "HoverBench", dependencies: ["DiveKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "DiveKitTests", dependencies: ["DiveKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)

#if os(Windows)
    // Sources/Windows gives the shared code the Apple modules it imports, over Win32.
    let system = [
        "ole32", "oleaut32", "uiautomationcore", "user32", "dwmapi", "version", "shlwapi", "shell32", "advapi32", "winhttp", "ws2_32", "gdi32", "windowscodecs",
        "windowsapp", "avrt", "crypt32", "mf", "mfplat", "mfreadwrite", "mfuuid", "msdmo", "dmoguids", "wmcodecdspuuid", "sapi", "strmiids", "oleacc",
        "userenv", "elscore", "d2d1", "d3d11", "dcomp", "dwrite", "shcore", "wintrust", "dxguid", "dxgi", "imm32", "comctl32", "comdlg32",
    ]
    let apple = [
        "AppKit", "ApplicationServices", "AudioToolbox", "AVFAudio", "AVFoundation", "CoreAudio", "CoreGraphics", "CoreImage", "CoreMedia", "CoreML",
        "CoreText", "CoreVideo", "Darwin", "ImageIO", "JavaScriptCore", "NaturalLanguage", "Network", "os", "QuartzCore", "ScreenCaptureKit", "Security",
        "simd", "SwiftUI",
        "UniformTypeIdentifiers", "VideoToolbox", "Vision",
    ]
    let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
    package.products = [.library(name: "DiveKit", targets: ["DiveKit"]), .executable(name: "Hover", targets: ["Hover"])]
    package.targets =
        [
            .target(name: "Carbon", path: "Sources/Windows/Carbon"),
            .target(
                name: "CHoverWin", path: "Sources/Windows/CHoverWin", cxxSettings: [.define("UNICODE"), .define("_UNICODE")],
                linkerSettings: system.map { .linkedLibrary($0) }),
            .target(name: "MacCompat", dependencies: ["Carbon", "CHoverWin"], path: "Sources/Windows/MacCompat", swiftSettings: v5),
            .target(
                name: "CryptoKit", path: "Sources/Windows/Apple/CryptoKit", swiftSettings: v5, linkerSettings: [.linkedLibrary("bcrypt")]),
            .target(
                name: "DiveKit", dependencies: ["Carbon", "CHoverWin", "CryptoKit"] + apple.map { .init(stringLiteral: $0) },
                exclude: [
                    "Audio/ParakeetCoreML.swift", "Audio/ParakeetFiles.swift", "Audio/SileroVAD.swift", "Audio/SmartTurn.swift", "Audio/VoiceIO.swift",
                    "Input/AppScript.swift", "Model/MacSeal.swift", "Screen/Camera.swift",
                ], swiftSettings: v5),
            .executableTarget(
                name: "Hover", dependencies: ["CryptoKit", "DiveKit", "HoverSandbox"],
                exclude: [
                    "LinkReview.swift", "MadeTools.swift", "MenuBarIcon.swift", "Setup/LegalPage.swift", "Setup/MenuPage.swift", "Setup/OwnServerViews.swift",
                    "Setup/Permissions.swift",
                    "Setup/SetupMotion.swift", "Setup/SetupTheme.swift", "Setup/SetupViews.swift", "Setup/SetupWindow.swift", "UninstallHover.swift",
                    "Updater.swift", "WindowControls.swift", "main.swift",
                ], swiftSettings: v5),
            .executableTarget(
                name: "HoverSandbox", path: "Sources/Windows/HoverSandbox", exclude: ["quickjs"], cSettings: [.define("_CRT_SECURE_NO_WARNINGS")],
                linkerSettings: [.linkedLibrary("advapi32"), .linkedLibrary("ws2_32")]),
            .executableTarget(
                name: "SelfTest", dependencies: ["CryptoKit", "DiveKit", "HoverSandbox"], path: "Tests/SelfTest", swiftSettings: v5,
                linkerSettings: [.linkedLibrary("bcrypt")]),
            .executableTarget(name: "CompatCheck", dependencies: ["CryptoKit", "MacCompat"], path: "Tests/Windows/CompatCheck", swiftSettings: v5),
        ] + apple.map { .target(name: $0, dependencies: ["MacCompat"], path: "Sources/Windows/Apple/" + $0, swiftSettings: v5) }
    package.cxxLanguageStandard = .cxx20
#endif

#if os(Linux)
    // For benchmarks on an X11 desktop: the agent without its windows, voice, camera or updates. Sources/Windows/MacCompat gives the
    // shared code Apple's modules, over X11 here; Sources/Linux/CHoverWin implements the C headers of Windows' helpers.
    let apple = [
        "AppKit", "ApplicationServices", "AudioToolbox", "AVFAudio", "AVFoundation", "CoreAudio", "CoreGraphics", "CoreImage", "CoreMedia", "CoreML",
        "CoreText", "CoreVideo", "Darwin", "ImageIO", "JavaScriptCore", "NaturalLanguage", "Network", "os", "QuartzCore", "ScreenCaptureKit", "Security",
        "simd", "SwiftUI", "UniformTypeIdentifiers", "VideoToolbox", "Vision",
    ]
    let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
    // The C helpers' headers and libraries, as `pkg-config` gives them on Ubuntu (Sources/Linux/CHoverWin/test/Makefile has the list).
    let headers = [
        "/usr/include/libpng16", "/usr/include/webp", "/usr/include/freetype2", "/usr/include/leptonica", "/usr/include/at-spi-2.0",
        "/usr/include/dbus-1.0", "/usr/lib/x86_64-linux-gnu/dbus-1.0/include", "/usr/lib/aarch64-linux-gnu/dbus-1.0/include", "/usr/include/glib-2.0",
        "/usr/lib/x86_64-linux-gnu/glib-2.0/include", "/usr/lib/aarch64-linux-gnu/glib-2.0/include",
    ]
    let libraries = [
        "curl", "jpeg", "png16", "webp", "X11", "Xfixes", "Xcomposite", "fontconfig", "freetype", "tesseract", "atspi", "dbus-1", "gobject-2.0",
        "glib-2.0", "xcb", "pthread", "m",
    ]
    package.products = [.executable(name: "hover-run", targets: ["HoverRun"])]
    package.targets =
        [
            .target(name: "Carbon", path: "Sources/Windows/Carbon"),
            .systemLibrary(name: "CX11", path: "Sources/Linux/CX11"),
            .target(
                name: "CHoverWin", path: "Sources/Linux/CHoverWin", exclude: ["test", "NOTES.md", "BUILD.md"],
                cSettings: [.unsafeFlags(["-std=c11"] + headers.flatMap { ["-isystem", $0] })], linkerSettings: libraries.map { .linkedLibrary($0) }),
            // The files over Win32 are replaced by those of MacCompat/Linux.
            .target(
                name: "MacCompat", dependencies: ["Carbon", "CHoverWin", "CX11"], path: "Sources/Windows/MacCompat",
                exclude: [
                    "Displays.swift", "Events.swift", "Keyboard.swift", "Layouts.swift", "Listener.swift", "Menus.swift", "Monitors.swift", "Panels.swift",
                    "Workspace.swift",
                    // Hover's own windows: none on Linux.
                    "Layers.swift", "TextView.swift", "Views.swift",
                ],
                swiftSettings: v5),
            .target(name: "CryptoKit", path: "Sources/Windows/Apple/CryptoKit", swiftSettings: v5),
            .target(
                name: "DiveKit", dependencies: ["Carbon", "CHoverWin", "CryptoKit"] + apple.map { .init(stringLiteral: $0) },
                exclude: [
                    "Audio/ParakeetCoreML.swift", "Audio/ParakeetFiles.swift", "Audio/SileroVAD.swift", "Audio/SmartTurn.swift", "Audio/VoiceIO.swift",
                    "Input/AppScript.swift", "Model/MacSeal.swift", "Screen/Camera.swift",
                ], swiftSettings: v5),
            .executableTarget(name: "HoverRun", dependencies: ["DiveKit"], path: "Sources/Linux/HoverRun", swiftSettings: v5),
        ] + apple.map { .target(name: $0, dependencies: ["MacCompat"], path: "Sources/Windows/Apple/" + $0, swiftSettings: v5) }
#endif
