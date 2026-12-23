// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PortManager",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "PortManager", targets: ["PortManager"]),
        .executable(name: "portmanager-mcp", targets: ["portmanager-mcp"]),
    ],
    targets: [
        .target(name: "PortKit"),
        .executableTarget(name: "PortManager", dependencies: ["PortKit"]),
        .executableTarget(name: "portmanager-mcp", dependencies: ["PortKit"]),
        .testTarget(name: "PortKitTests", dependencies: ["PortKit"]),
    ]
)
