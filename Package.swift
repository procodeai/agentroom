// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentRoom",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentRoomCore", targets: ["AgentRoomCore"]),
        // The app's binary. scripts/build-app.sh copies it into AgentRoom.app as Contents/MacOS/AgentRoom.
        .executable(name: "AgentRoomApp", targets: ["AgentRoomApp"]),
        // The CLI, installed as ~/.local/bin/agentroom.
        .executable(name: "agentroom", targets: ["AgentRoomCLI"]),
    ],
    targets: [
        .target(name: "AgentRoomCore"),
        .executableTarget(name: "AgentRoomApp", dependencies: ["AgentRoomCore"]),
        .executableTarget(name: "AgentRoomCLI", dependencies: ["AgentRoomCore"]),
        .testTarget(name: "AgentRoomCoreTests", dependencies: ["AgentRoomCore"], resources: [.copy("Fixtures")]),
    ]
)
