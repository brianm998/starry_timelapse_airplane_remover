// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "replay",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "StarCore", path: "../../../StarCore")],
    targets: [.executableTarget(name: "replay", dependencies: [.product(name: "StarCore", package: "StarCore")])]
)
