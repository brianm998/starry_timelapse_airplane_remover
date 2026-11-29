// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// Paths for the pre-compiled StarDecisionTrees module and archive. macOS only: this
// package imports Cocoa and mach.
//
// The release artifacts (StarDecisionTrees/release.sh) are the default: every cli and
// daemon build uses them, so they are kept current. STAR_DT_CONFIG=debug selects the
// ones StarDecisionTrees/build_debug_lib.sh writes, which re-run.sh uses to verify
// the trees it has just built.
//
// Absolute, because swiftbuild resolves a relative unsafeFlags path from the repo
// root rather than from this directory (see cli/Package.swift).
let dtConfig = Context.environment["STAR_DT_CONFIG"] ?? "release"
let dtRoot = "\(Context.packageDirectory)/../StarDecisionTrees"
let dtInclude = "\(dtRoot)/include/\(dtConfig)/macos"
let dtLib = "\(dtRoot)/lib/\(dtConfig)/macos"
let dtLibFile = "\(dtLib)/libStarDecisionTrees.a"

// link in the pre compiled .a file for the decision trees
let dtLinkerSettings: [LinkerSetting] = [
  .unsafeFlags([
                 "-L\(dtLib)",
                 "-Xlinker", dtLibFile
               ]),
  .linkedLibrary("StarDecisionTrees")
]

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
        .package(name: "StarDecisionTrees", path: "../StarDecisionTrees"),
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
                             // import libStarDecisionTrees.a for references at compile time
                             "-l", "StarDecisionTrees",
                             "-I", dtInclude
                           ]),
            ],
            linkerSettings: dtLinkerSettings),
        .testTarget(
            name: "decision_tree_generatorTests",
            dependencies: [
              "decision_tree_generator",
              .product(name: "StarCore", package: "StarCore"),
            ],
            // Joined `-I<path>`: SwiftPM appends `-plugin-path` right after a test
            // target's unsafeFlags, and a trailing `-I` would swallow it.
            swiftSettings: [
              .unsafeFlags([
                             "-I\(dtInclude)"
                           ]),
            ],
            linkerSettings: dtLinkerSettings),
    ]
)
