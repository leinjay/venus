// swift-tools-version: 5.9
import PackageDescription

// Shared models, rules and model protocols can be tested without an iOS simulator or model download.
let package = Package(
    name: "VenusTaskCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "VenusTaskCore", targets: ["VenusTaskCore"])],
    dependencies: [.package(path: "Vendor/AgentRunKit")],
    targets: [
        .target(name: "VenusPerspectiveCore", path: "VenusTools/Tools/perspective/iOS/Models"),
        .testTarget(name: "VenusPerspectiveTests", dependencies: ["VenusPerspectiveCore"], path: "Tests/Perspective"),
        .target(name: "VenusSyncCore", path: "VenusTools/iOS/Remote/Core"),
        .testTarget(name: "VenusSyncTests", dependencies: ["VenusSyncCore"], path: "Tests/Remote"),
        .target(name: "VenusAtlasCore", path: "VenusTools/Tools/atlas/iOS/Core"),
        .testTarget(name: "VenusAtlasTests", dependencies: ["VenusAtlasCore"], path: "Tests/Atlas"),
        .target(name: "VenusAssistantCore", dependencies: ["AgentRunKit"], path: "VenusTools/Tools/assistant/Core"),
        .testTarget(name: "VenusAssistantTests", dependencies: ["VenusAssistantCore"], path: "Tests/Assistant"),
        .target(name: "VenusChatCore", path: "VenusTools/Shared/Chat/Core"),
        .testTarget(name: "VenusChatCoreTests", dependencies: ["VenusChatCore"], path: "Tests/Chat"),
        .target(name: "VenusRecordingCore", path: "VenusTools/Tools/audio/Shared"),
        .target(name: "VenusAudioInbox", path: "VenusTools/Tools/audiov2/iOS/Share",
                exclude: ["AudioShareViewController.swift", "Info.plist", "VenusAudioGroup.entitlements"]),
        .testTarget(name: "VenusRecordingCoreTests", dependencies: ["VenusRecordingCore", "VenusAudioInbox"], path: "Tests/audio"),
        .target(name: "VenusTaskCore", path: "VenusTools/Tools/task/Shared"),
        .target(name: "VenusModelCore", path: "VenusTools/iOS/AI", exclude: ["Services", "Stores"], sources: ["Models", "Transport"]),
        .testTarget(name: "VenusModelCoreTests", dependencies: ["VenusModelCore"], path: "Tests/Models"),
        .testTarget(name: "VenusTaskCoreTests", dependencies: ["VenusTaskCore"], path: "Tests/task")
    ]
)
