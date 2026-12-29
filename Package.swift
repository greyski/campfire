// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Campfire",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "Campfire", targets: ["Campfire"]),
        .library(name: "CampfireLAN", targets: ["CampfireLAN"]),
        .library(name: "CampfireRelay", targets: ["CampfireRelay"]),
    ],
    targets: [
        .target(name: "CampfireCore"),
        .target(name: "Campfire", dependencies: ["CampfireCore"]),
        .target(name: "CampfireLAN", dependencies: ["CampfireCore"]),
        .target(name: "CampfireRelay", dependencies: ["CampfireCore"]),
        .testTarget(name: "CampfireTests", dependencies: ["Campfire", "CampfireLAN", "CampfireRelay"]),
    ]
)
