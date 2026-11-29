// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// Absolute paths, not "../StarDecisionTrees/...": swiftbuild runs the Swift driver
// with -working-directory at the repo root, so relative paths in unsafeFlags
// resolve beside the checkout. Artifacts are the release/macos ones that
// StarDecisionTrees/release.sh and .mason/scripts/link-artifacts.sh provide
// (same as cli/Package.swift).
let dtRoot = "\(Context.packageDirectory)/../StarDecisionTrees"
#if os(macOS)
let dtIncludeDebug   = "\(dtRoot)/include/release/macos"
let dtLibDebug       = "\(dtRoot)/lib/release/macos"
let dtLibDebugFile   = "\(dtRoot)/lib/release/macos/libStarDecisionTrees.a"
#elseif os(Linux)
let dtIncludeDebug   = "\(dtRoot)/include/release/linux"
let dtLibDebug       = "\(dtRoot)/lib/release/linux"
let dtLibDebugFile   = "\(dtRoot)/lib/release/linux/libStarDecisionTrees.a"
#elseif os(Windows)
let dtIncludeDebug   = "\(dtRoot)/include/release/windows"
let dtLibDebug       = "\(dtRoot)/lib/release/windows"
let dtLibDebugFile   = "\(dtRoot)/lib/release/windows/StarDecisionTrees.lib"
#else
let dtIncludeDebug   = "\(dtRoot)/include/debug"
let dtLibDebug       = "\(dtRoot)/lib/debug"
let dtLibDebugFile   = "\(dtRoot)/lib/debug/libStarDecisionTrees.a"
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
                             // import libStarDecisionTrees.a for references at compile time
                             "-l", "StarDecisionTrees",
                             "-I", dtIncludeDebug
                           ]),
            ],
            linkerSettings: [
              .unsafeFlags([
                             // use old, slower linker for now to avoid so many linker warnings
                             "-Xlinker", "-ld_classic",
                             
                             // link in pre compiled .a file for the decision trees 
                             "-L\(dtLibDebug)",
                             "-Xlinker", dtLibDebugFile
                           ]),
              .linkedLibrary("StarDecisionTrees")
            ]),
        .testTarget(
            name: "decision_tree_generatorTests",
            dependencies: ["decision_tree_generator"],
            // `@testable import decision_tree_generator` pulls in its `import
            // StarDecisionTrees`, so the tests need the same include path and archive.
            // Joined `-I<path>`, not `-I <path>`: SwiftPM appends `-plugin-path` for the
            // testing library right after a test target's unsafeFlags, and a trailing
            // `-I` swallows it (same as cli/Package.swift).
            swiftSettings: [
              .unsafeFlags(["-I\(dtIncludeDebug)"]),
            ],
            linkerSettings: [
              .unsafeFlags([
                             "-Xlinker", "-ld_classic",
                             "-L\(dtLibDebug)",
                             "-Xlinker", dtLibDebugFile
                           ]),
              .linkedLibrary("StarDecisionTrees")
            ]),
    ]
)
