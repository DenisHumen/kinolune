// swift-tools-version: 5.9
// SPDX-License-Identifier: MPL-2.0
//
// pa_media_session (PLAY-DSK-006): Now Playing and the remote commands of
// iPhone, iPad and Mac. Flutter links this package (Swift Package Manager)
// through a symlink next to its FlutterFramework package;
// pa_media_session.podspec next to this folder serves CocoaPods builds with
// the same sources.
import PackageDescription

let package = Package(
    name: "pa_media_session",
    platforms: [.iOS("13.0"), .macOS("11.0")],
    products: [
        .library(name: "pa-media-session", targets: ["pa_media_session"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
    ],
    targets: [
        .target(
            name: "pa_media_session",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ]
        ),
    ]
)
