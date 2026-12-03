// swift-tools-version:5.9
// SPDX-License-Identifier: MPL-2.0
//
// AlphaAudioKit (MUS-016): music playback on Apple in libmpv audio mode, the
// Apple part of MUS-002 (research 02 §5.2, variant A; ADR-0024). The same
// audio profile as `AudioProfile` in pa_player: gapless, prefetch,
// ReplayGain track/album/auto, pre-amp, clipping prevention.
//
// The module is named AlphaAudioKit (not AudioKit) so it never clashes with
// the third-party AudioKit library in an app.
//
// libmpv and FFmpeg: our LGPL-2.1-or-later builds (tools/mpv) through the
// local package MPVLGPL (PLAY-APL-013); fill ../MPVLGPL/Frameworks first.
// No MPVKit (its FFmpeg is LGPL-3.0): ../AlphaPlayerKit/scripts/check-license.sh
// checks this manifest and the linked binaries in CI.
import PackageDescription

let package = Package(
    name: "AlphaAudioKit",
    // Same minimums as MPVLGPL and AlphaPlayerKit.
    platforms: [.iOS(.v15), .tvOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "AlphaAudioKit", targets: ["AlphaAudioKit"]),
    ],
    dependencies: [
        .package(path: "../MPVLGPL"),
    ],
    targets: [
        .target(
            name: "AlphaAudioKit",
            dependencies: [
                .product(name: "MPVLGPL", package: "MPVLGPL"),
            ]
        ),
        .testTarget(name: "AlphaAudioKitTests", dependencies: ["AlphaAudioKit"]),
    ]
)
