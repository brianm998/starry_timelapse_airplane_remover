// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
  name: "HorizonReview",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "HorizonReview", targets: ["HorizonReview"]),
  ],
  targets: [
    .target(name: "HorizonReviewKit"),
    .executableTarget(name: "HorizonReview", dependencies: ["HorizonReviewKit"]),
    .testTarget(name: "HorizonReviewKitTests", dependencies: ["HorizonReviewKit"],
                resources: [.copy("Fixtures")]),
  ]
)
