// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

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
                             // headers for the pre compiled decision trees
                             "-I", "../StarDecisionTrees/include/debug/macos"
                           ]),
            ],
            linkerSettings: [
              .unsafeFlags([
                             // no -ld_classic: the classic linker asserts in dylibToOrdinal here
                             // link in pre compiled .a file for the decision trees 
                             "-L../StarDecisionTrees/lib/debug/macos",
                             "-Xlinker", "../StarDecisionTrees/lib/debug/macos/libStarDecisionTrees.a"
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
                             "-I../StarDecisionTrees/include/debug/macos"
                           ]),
            ],
            linkerSettings: [
              .unsafeFlags([
                             // no -ld_classic, same as the executable
                             "-L../StarDecisionTrees/lib/debug/macos",
                             "-Xlinker", "../StarDecisionTrees/lib/debug/macos/libStarDecisionTrees.a"
                           ]),
            ]),
    ]
)
