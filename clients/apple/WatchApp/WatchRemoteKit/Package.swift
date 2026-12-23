// swift-tools-version:5.9
// SPDX-License-Identifier: MPL-2.0
// EXT-002: the watch remote without its screens: the words between the
// watch and the iPhone, and the state of the remote. `swift test` runs on a
// Mac.
import PackageDescription

let package = Package(
    name: "WatchRemoteKit",
    platforms: [.watchOS(.v10), .macOS(.v14)],
    products: [.library(name: "WatchRemoteKit", targets: ["WatchRemoteKit"])],
    targets: [
        .target(name: "WatchRemoteKit"),
        .testTarget(name: "WatchRemoteKitTests", dependencies: ["WatchRemoteKit"]),
    ]
)
