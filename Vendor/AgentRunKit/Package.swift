// swift-tools-version: 6.1
import PackageDescription

// Same agent loop as upstream v6.1.0. See README.md for the supported subset.
let package = Package(
    name: "AgentRunKit",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "AgentRunKit", targets: ["AgentRunKit"])],
    targets: [.target(name: "AgentRunKit")]
)
