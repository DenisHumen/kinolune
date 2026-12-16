// swift-tools-version:5.9
// SPDX-License-Identifier: MPL-2.0
//
// AlphaPlayerKit: Apple playback engines behind the core `PlayerEngine`
// contract (PLAY-APL, ADR-0003, ADR-0017). Used by the Flutter plugin
// pa_player_apple (PLAY-APL-004) and the tvOS app (TV-*).
//
// libmpv and FFmpeg: our LGPL-2.1-or-later builds (tools/mpv) through the
// local package MPVLGPL (PLAY-APL-013); fill ../MPVLGPL/Frameworks first.
// No MPVKit (its FFmpeg is LGPL-3.0): scripts/check-license.sh rejects it in
// the manifest and LGPL-3.0/GPL markers in the linked binaries, in CI.
import PackageDescription

let package = Package(
    name: "AlphaPlayerKit",
    // Same minimums as PACore and MPVLGPL.
    platforms: [.iOS(.v15), .tvOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "AlphaPlayerKit", targets: ["AlphaPlayerKit"]),
    ],
    dependencies: [
        // Rust core over UniFFI; run tools/bindings/build-xcframework.sh first.
        .package(path: "../../../tools/bindings/PACore"),
        .package(path: "../MPVLGPL"),
    ],
    targets: [
        .target(
            name: "AlphaPlayerKit",
            dependencies: [
                .product(name: "PACore", package: "PACore"),
                .product(name: "MPVLGPL", package: "MPVLGPL"),
                .product(name: "PAFFmpeg", package: "MPVLGPL"),
            ]
        ),
        .testTarget(
            name: "AlphaPlayerKitTests",
            dependencies: [
                "AlphaPlayerKit",
                .product(name: "PACore", package: "PACore"),
            ]
        ),
    ]
)
