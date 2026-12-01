// swift-tools-version: 5.9
// SPDX-License-Identifier: MPL-2.0
//
// pa_player_apple (PLAY-APL-004): Flutter plugin over AlphaPlayerKit
// (clients/apple/AlphaPlayerKit) for iOS, iPadOS and macOS.
//
// Flutter links this package through a symlink next to its FlutterFramework
// package, so "../FlutterFramework" is relative to the link, while
// AlphaPlayerKit is found from the real location of this file in the
// repository. PA_ALPHAPLAYERKIT_PATH overrides it.
//
// NOT FOR RELEASE while AlphaPlayerKit uses MPVKit (FFmpeg LGPL-3.0): App
// Store builds wait for PLAY-APL-013 (own LGPL-2.1 FFmpeg and libmpv).
import Foundation
import PackageDescription

let here = URL(fileURLWithPath: Context.packageDirectory).resolvingSymlinksInPath()
let alphaPlayerKit = Context.environment["PA_ALPHAPLAYERKIT_PATH"]
    ?? here.appendingPathComponent("../../../../../apple/AlphaPlayerKit").standardizedFileURL.path

let package = Package(
    name: "pa_player_apple",
    platforms: [.iOS("15.0"), .macOS("12.0")],
    products: [
        .library(name: "pa-player-apple", targets: ["pa_player_apple"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
        .package(name: "AlphaPlayerKit", path: alphaPlayerKit),
        .package(name: "PACore", path: URL(fileURLWithPath: alphaPlayerKit)
            .appendingPathComponent("../../../tools/bindings/PACore").standardizedFileURL.path),
    ],
    targets: [
        .target(
            name: "pa_player_apple",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
                .product(name: "AlphaPlayerKit", package: "AlphaPlayerKit"),
                .product(name: "PACore", package: "PACore"),
            ]
        ),
    ]
)
