// swift-tools-version: 6.0
import PackageDescription

// Absolute, not "../StarDecisionTrees/...": under swiftbuild (the `swift build`
// default as of Swift 6.4) the Swift driver's working directory is the repo root,
// not this package, so a relative -I misses the module. See cli/Package.swift.
let dtRoot = "\(Context.packageDirectory)/../StarDecisionTrees"
#if os(macOS)
let dtInclude = "\(dtRoot)/include/release/macos"
let dtLib     = "\(dtRoot)/lib/release/macos"
let dtLibFile = "\(dtRoot)/lib/release/macos/libStarDecisionTrees.a"
#elseif os(Linux)
let dtInclude = "\(dtRoot)/include/release/linux"
let dtLib     = "\(dtRoot)/lib/release/linux"
let dtLibFile = "\(dtRoot)/lib/release/linux/libStarDecisionTrees.a"
#elseif os(Windows)
let dtInclude = "\(dtRoot)/include/release/windows"
let dtLib     = "\(dtRoot)/lib/release/windows"
let dtLibFile = "\(dtRoot)/lib/release/windows/StarDecisionTrees.lib"
#else
let dtInclude = "\(dtRoot)/include/release/macos"
let dtLib     = "\(dtRoot)/lib/release/macos"
let dtLibFile = "\(dtRoot)/lib/release/macos/libStarDecisionTrees.a"
#endif

// SwiftPM on Windows does not rename an executable target's `main` for the test bundle, so `@testable import stard` fails to
// link with "duplicate symbol: main" (see cli/Package.swift). With STARD_TEST_LIBRARY set, only for running the tests there
// (cli.yml's `windows` job), stard is a library without `@main`, and the test target compiles only the files listed below:
// much of the rest is POSIX-only. Unset, which every build of the stard program is, nothing changes.
// A new test of Windows-only behaviour has to be added to the list.
// Whoever runs the tests with it set must also pass `-Xswiftc -I<the dtInclude directory>`: SwiftPM's generated
// test-discovery module gets none of the flags below, and a library's module, unlike an executable's, does not pass the
// include path on to it ("missing required module 'StarDecisionTrees'").
let stardAsLibrary = Context.environment["STARD_TEST_LIBRARY"] != nil
let libraryTestSources: [String]? = stardAsLibrary
    ? ["FramingTests.swift", "LabelImageCacheTests.swift", "StdioTransportTests.swift"]
    : nil

let stardDependencies: [Target.Dependency] = [
    "StarDaemonMessages",
    .product(name: "StarCore",     package: "StarCore"),
    .product(name: "ArgumentParser", package: "swift-argument-parser"),
    .product(name: "SwiftProtobuf", package: "swift-protobuf"),
]
let stardSwiftSettings: [SwiftSetting] = [
    .unsafeFlags(["-l", "StarDecisionTrees", "-I", dtInclude]),
]
let stardLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-L\(dtLib)", "-Xlinker", dtLibFile]),
    .linkedLibrary("StarDecisionTrees"),
]
let stardTarget: Target = stardAsLibrary
    ? .target(
        name: "stard",
        dependencies: stardDependencies,
        path: "Sources/stard",
        swiftSettings: stardSwiftSettings + [.define("STARD_AS_LIBRARY")],
        linkerSettings: stardLinkerSettings
    )
    : .executableTarget(
        name: "stard",
        dependencies: stardDependencies,
        path: "Sources/stard",
        swiftSettings: stardSwiftSettings,
        linkerSettings: stardLinkerSettings
    )

let package = Package(
    name: "StarDaemon",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
        .package(name: "StarCore", path: "../StarCore"),
        // The floor is the newest release Swift 6.0 (the Linux builds) can use: 1.38.0 needs 6.1 and
        // 1.40.0 needs 6.2.  Package.resolved pins the newest; an older toolchain resolves below it.
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.37.0"),
    ],
    targets: [
        .target(
            name: "StarDaemonMessages",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Sources/StarDaemonMessages"
        ),
        stardTarget,
        .testTarget(
            name: "StarDaemonTests",
            dependencies: [
                // Depending on stard itself is what lets the tests exercise the real
                // Mapping/Dispatcher/SessionManager, so a change there fails a test.
                // cli/Package.swift already takes this shape for the `star`
                // executable target.
                "stard",
                "StarDaemonMessages",
                .product(name: "StarCore", package: "StarCore"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Tests/StarDaemonTests",
            sources: libraryTestSources,
            // `@testable import stard` pulls in stard's own `import StarDecisionTrees`, so
            // the test bundle needs the same include path and archive the executable does.
            // Joined `-I<path>`, not `-I <path>`: SwiftPM appends `-plugin-path` for the
            // testing library right after a test target's unsafeFlags, and a trailing `-I`
            // would swallow it.
            swiftSettings: [
                .unsafeFlags(["-I\(dtInclude)"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(dtLib)", "-Xlinker", dtLibFile]),
                .linkedLibrary("StarDecisionTrees"),
            ]
        ),
    ]
)
