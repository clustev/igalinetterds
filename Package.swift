// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RDSShadowMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RDSShadowMac", targets: ["RDSShadowMac"])
    ],
    targets: [
        .executableTarget(
            name: "RDSShadowMac",
            resources: [.copy("Resources/rds_bridge.py")]
        )
    ],
    swiftLanguageModes: [.v6]
)
