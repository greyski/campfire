// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Campfire",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "Campfire", targets: ["Campfire"]),
        .library(name: "CampfireLAN", targets: ["CampfireLAN"]),
    ],
    targets: [
        .target(name: "CampfireCore"),
        .target(name: "Campfire", dependencies: ["CampfireCore"]),
        .target(name: "CampfireLAN", dependencies: ["CampfireCore"]),
        .testTarget(name: "CampfireTests", dependencies: ["Campfire", "CampfireLAN"]),
    ]
)
