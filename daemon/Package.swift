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

// SwiftPM on Windows does not rename an executable target's `main` for the test bundle, so `@testable import` of an executable
// fails to link with "duplicate symbol: main" (see cli/Package.swift). So on every platform stard's code is the library
// `StardLib` and the `stard` program is one file over it. StarDecisionTrees is imported and linked by the program only: a
// library that imports it breaks SwiftPM's test discovery on Windows ("missing required module 'StarDecisionTrees'").

// Left out of the test build on Windows, each for the reason beside it. Every other test file runs there, a new one included.
// Where one test of a file cannot run on Windows, use `#if !os(Windows)` around it rather than excluding the file.
#if os(Windows)
let testsNotBuiltHere: [String] = [
    "StubVideoTools.swift",                      // fake ffmpeg and ffprobe that are /bin/sh scripts
    "DownloadVideoHandlerTests.swift",           // needs VideoDownloadStubServer
    "VideoDownloadStubServer.swift",             // stub HTTP server on BSD sockets
    "HelpRPCTests.swift",                        // stub HTTP server on BSD sockets
    "HorizonSubmissionRPCTests.swift",           // stub HTTP server on BSD sockets
    "DaemonRawCallNotificationTests.swift",      // the daemon it talks to is /bin/sh
    "DaemonTestTimeoutTests.swift",              // its stuck and dead daemons are /bin/sleep and /usr/bin/true
]
#else
let testsNotBuiltHere: [String] = []
#endif

// A program WindowsCrashReportTests runs to crash or interrupt a real process; nothing ships it.  Windows only, and no
// dependency of the tests on it: there that fails to link (duplicate `main`).  `swift test` builds it all the same.
#if os(Windows)
let windowsProbeTargets: [Target] = [
    .executableTarget(name: "StarWindowsProbe",
                      dependencies: [.product(name: "StarCore", package: "StarCore")],
                      path: "Tests/StarWindowsProbe"),
]
#else
let windowsProbeTargets: [Target] = []
#endif

let package = Package(
    name: "StarDaemon",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
        .package(name: "StarCore", path: "../StarCore"),
        // Every release build uses Swift 6.4.4 and gets the release Package.resolved pins.  The floor
        // stays low so an older local toolchain still resolves: 1.38.0 needs Swift 6.1, 1.40.0 needs 6.2.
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
        .target(
            name: "StardLib",
            dependencies: [
                "StarDaemonMessages",
                .product(name: "StarCore",     package: "StarCore"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Sources/stard"
        ),
        .executableTarget(
            name: "stard",
            dependencies: [
                "StardLib",
                .product(name: "StarCore", package: "StarCore"),
            ],
            path: "Sources/stard-main",
            swiftSettings: [
                .unsafeFlags(["-l", "StarDecisionTrees", "-I", dtInclude]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(dtLib)", "-Xlinker", dtLibFile]),
                .linkedLibrary("StarDecisionTrees"),
            ]
        ),
        .testTarget(
            name: "StarDaemonTests",
            dependencies: [
                // Depending on StardLib is what lets the tests exercise the real
                // Mapping/Dispatcher/SessionManager, so a change there fails a test.
                "StardLib",
                "StarDaemonMessages",
                .product(name: "StarCore", package: "StarCore"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Tests/StarDaemonTests",
            exclude: testsNotBuiltHere,
            // Release cross-module optimization copies short test bodies into swiftbuild's Windows test runner, which
            // links only this module and so lacks the symbols they use (StardLib's). See docs/decisions/4065.
            swiftSettings: [.unsafeFlags(["-disable-cmo"], .when(platforms: [.windows]))]
        ),
    ] + windowsProbeTargets
)
