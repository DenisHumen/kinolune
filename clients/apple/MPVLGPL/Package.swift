// swift-tools-version:5.9
// SPDX-License-Identifier: MPL-2.0
//
// MPVLGPL (PLAY-APL-013): our LGPL-2.1-or-later libmpv (mpv -Dgpl=false) and
// FFmpeg (no --enable-version3) from tools/mpv as dynamic xcframeworks for
// iOS, iOS Simulator, tvOS, tvOS Simulator and macOS. Replaces MPVKit, whose
// FFmpeg is LGPL-3.0, so App Store builds pass the store licence profile.
//
// Frameworks/ is not in git: fill it with scripts/make-xcframeworks.sh from
// tools/mpv outputs or the CI artifacts libmpv-<target> (see README.md).
import PackageDescription

let ffmpeg = ["Avcodec", "Avfilter", "Avformat", "Avutil", "Swresample", "Swscale"]

let package = Package(
    name: "MPVLGPL",
    platforms: [.iOS(.v15), .tvOS(.v15), .macOS(.v12)],
    products: [
        // `import Libmpv` (mpv/client.h, render.h, render_gl.h, stream_cb.h).
        // A source target in front of the binaries: see Sources/MPVLGPL.
        .library(name: "MPVLGPL", targets: ["MPVLGPL"]),
        // `import PAFFmpeg` (PLAY-APL-005): the demuxer and decoders of our
        // FFmpeg behind plain C types, for our own engine; and libass, which
        // is inside Libmpv, for styled subtitles (PLAY-APL-010).
        .library(name: "PAFFmpeg", targets: ["PAFFmpeg"]),
    ],
    targets: [
        .target(name: "MPVLGPL", dependencies: (["Libmpv"] + ffmpeg).map { Target.Dependency.target(name: $0) }),
        .target(
            name: "PAFFmpeg",
            dependencies: ["Libmpv", "Avcodec", "Avformat", "Avutil", "Swresample", "Swscale"].map { Target.Dependency.target(name: $0) },
            // The headers of the very build in Frameworks (make-xcframeworks.sh).
            cSettings: [.headerSearchPath("../../Frameworks/ffmpeg-include")]
        ),
        .binaryTarget(name: "Libmpv", path: "Frameworks/Libmpv.xcframework"),
    ] + ffmpeg.map { .binaryTarget(name: $0, path: "Frameworks/\($0).xcframework") }
)
