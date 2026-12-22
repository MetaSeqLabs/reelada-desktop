// swift-tools-version: 6.2
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription

let package = Package(
  name: "ReeladaCommunity",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "ClipRayCore", targets: ["ClipRayCore"]),
    .executable(name: "ReeladaCommunity", targets: ["ClipRayDesktop"])
  ],
  targets: [
    .target(name: "ClipRayCore", path: "Shared/Sources"),
    .executableTarget(name: "ClipRayDesktop", dependencies: ["ClipRayCore"], resources: [.copy("locales")]),
    .testTarget(name: "ClipRayCoreTests", dependencies: ["ClipRayCore"], path: "Shared/Tests"),
    .testTarget(name: "ClipRayDesktopTests", dependencies: ["ClipRayDesktop", "ClipRayCore"])
  ]
)
