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
        .library(name: "AgentCore", targets: ["AgentCore"]),
        .library(name: "SensorCore", targets: ["SensorCore"]),
        .library(name: "LocalAPICore", targets: ["LocalAPICore"]),
        .library(name: "CanvasCore", targets: ["CanvasCore"]),
        .library(name: "UICore", targets: ["UICore"]),
        .library(name: "RoomCore", targets: ["RoomCore"]),
        .executable(name: "tfdl", targets: ["tfdl"]),
    ],
    targets: [
        .target(name: "ModelDownloadCore", path: "Sources/Models/Core"),
        .target(name: "VoiceCore", path: "Sources/Voice/Core"),
        .target(name: "AgentCore", path: "Sources/Agent/Core"),
        .target(name: "SensorCore", path: "Sources/Sensors/Core"),
        .target(name: "LocalAPICore", path: "Sources/API/Core"),
        .target(name: "CanvasCore", path: "Sources/Canvas/Core"),
        .target(name: "UICore", path: "Sources/UI/Core"),
        .target(name: "RoomCore", path: "Sources/Room/Core"),
        .executableTarget(name: "tfdl", dependencies: ["ModelDownloadCore"], path: "Tools/tfdl"),
        .testTarget(name: "ModelDownloadCoreTests", dependencies: ["ModelDownloadCore", "tfdl"], path: "Tests/ModelDownloadCoreTests"),
        .testTarget(name: "VoiceCoreTests", dependencies: ["VoiceCore"], path: "Tests/VoiceCoreTests"),
        .testTarget(name: "AgentCoreTests", dependencies: ["AgentCore"], path: "Tests/AgentCoreTests", exclude: ["Fixtures"]),
        .testTarget(name: "SensorCoreTests", dependencies: ["SensorCore"], path: "Tests/SensorCoreTests"),
        .testTarget(name: "LocalAPICoreTests", dependencies: ["LocalAPICore"], path: "Tests/LocalAPICoreTests"),
        .testTarget(name: "CanvasCoreTests", dependencies: ["CanvasCore"], path: "Tests/CanvasCoreTests"),
        .testTarget(name: "UICoreTests", dependencies: ["UICore"], path: "Tests/UICoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
