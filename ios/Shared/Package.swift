// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "HoverShared", platforms: [.iOS("27.0"), .macOS(.v14)],
    products: [.library(name: "DiveKit", targets: ["DiveKit"])],
    targets: [
        // DiveKit/ is made from Sources/DiveKit by sync.py, and is not in git. iOS/ is the phone's own part.
        .target(
            name: "DiveKit", path: ".", exclude: ["Checks", "Hear", "sync.py", "check-ios.sh", "left-out.txt", "BASE", "LICENSE"],
            sources: ["DiveKit", "iOS"], swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-O"])]),
        // On the Mac, without a phone or a key: swift run PhoneCheck
        .executableTarget(name: "PhoneCheck", dependencies: ["DiveKit"], path: "Checks", swiftSettings: [.swiftLanguageMode(.v5)]),
        // What the phone hears in sound files: swift run Hear fr-FR one.aiff two.aiff
        .executableTarget(name: "Hear", dependencies: ["DiveKit"], path: "Hear", swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
