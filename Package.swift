// swift-tools-version:5.9
// The part of the model download that needs no phone: manifest, resume arithmetic, sha256 check, the partial
// folder and the downloader itself. The app compiles the same files as part of its own target (project.yml takes
// everything under Sources), so `swift test` on a Mac exercises the code that ships.
import PackageDescription

let package = Package(
    name: "ModelDownloadCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "ModelDownloadCore", targets: ["ModelDownloadCore"]),
        .library(name: "VoiceCore", targets: ["VoiceCore"]),
        .executable(name: "tfdl", targets: ["tfdl"]),
    ],
    targets: [
        .target(name: "ModelDownloadCore", path: "Sources/Models/Core"),
        .target(name: "VoiceCore", path: "Sources/Voice/Core"),
        .executableTarget(name: "tfdl", dependencies: ["ModelDownloadCore"], path: "Tools/tfdl"),
        .testTarget(name: "ModelDownloadCoreTests", dependencies: ["ModelDownloadCore", "tfdl"], path: "Tests/ModelDownloadCoreTests"),
        .testTarget(name: "VoiceCoreTests", dependencies: ["VoiceCore"], path: "Tests/VoiceCoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
