// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// Absolute paths, not relative ones: swiftbuild runs the Swift driver
// with -working-directory at the repo root under `--package-path`, so relative paths
// in unsafeFlags resolve beside the checkout. Artifacts are the release/<platform>
// ones that StarDecisionTrees/release.sh and .mason/scripts/link-artifacts.sh provide
// (same as cli/Package.swift).
//
// On macOS release is the default because every cli and daemon build uses those
// artifacts, so they are kept current. STAR_DT_CONFIG=debug selects the ones
// StarDecisionTrees/build_debug_lib.sh writes, which re-run.sh uses to verify the
// trees it has just built.
let dtRoot = "\(Context.packageDirectory)/../StarDecisionTrees"
#if os(macOS)
let dtConfig  = Context.environment["STAR_DT_CONFIG"] ?? "release"
let dtInclude = "\(dtRoot)/include/\(dtConfig)/macos"
let dtLib     = "\(dtRoot)/lib/\(dtConfig)/macos"
let dtLibFile = "\(dtLib)/libStarDecisionTrees.a"
#elseif os(Linux)
let dtInclude = "\(dtRoot)/include/release/linux"
let dtLib     = "\(dtRoot)/lib/release/linux"
let dtLibFile = "\(dtRoot)/lib/release/linux/libStarDecisionTrees.a"
#elseif os(Windows)
let dtInclude = "\(dtRoot)/include/release/windows"
let dtLib     = "\(dtRoot)/lib/release/windows"
let dtLibFile = "\(dtRoot)/lib/release/windows/StarDecisionTrees.lib"
#else
let dtInclude = "\(dtRoot)/include/debug"
let dtLib     = "\(dtRoot)/lib/debug"
let dtLibFile = "\(dtRoot)/lib/debug/libStarDecisionTrees.a"
#endif

let package = Package(
    name: "decision_tree_generator",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        // Dependencies declare other packages that this package depends on.
        // .package(url: /* package url */, from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.0.0"),
        .package(name: "StarCore", path: "../StarCore"),
    ],
    targets: [
        // Targets are the basic building blocks of a package. A target can define a module or a test suite.
        // Targets can depend on other targets in this package, and on products in packages this package depends on.
        .executableTarget(
            name: "decision_tree_generator",
            dependencies: [
              .product(name: "ArgumentParser", package: "swift-argument-parser"),
              .product(name: "StarCore", package: "StarCore"),
            ],
            swiftSettings: [
              .unsafeFlags([
                             // headers for the pre compiled decision trees
                             "-I", dtInclude
                           ]),
            ],
            linkerSettings: [
              .unsafeFlags([
                             // no -ld_classic: the classic linker asserts in dylibToOrdinal here
                             // link in pre compiled .a file for the decision trees 
                             "-L\(dtLib)",
                             "-Xlinker", dtLibFile
                           ]),
            ]),
        .testTarget(
            name: "decision_tree_generatorTests",
            dependencies: [
              "decision_tree_generator",
              .product(name: "StarCore", package: "StarCore"),
            ],
            swiftSettings: [
              .unsafeFlags([
                             // the executable module imports StarDecisionTrees. One joined
                             // argument: SwiftPM dedups flags it propagates to the test runner,
                             // which strips the second copy of a separate path and leaves a bare -I
                             "-I\(dtInclude)"
                           ]),
            ],
            linkerSettings: [
              .unsafeFlags([
                             // no -ld_classic, same as the executable
                             "-L\(dtLib)",
                             "-Xlinker", dtLibFile
                           ]),
            ]),
    ]
)
