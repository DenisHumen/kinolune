// swift-tools-version: 5.9
// SPDX-License-Identifier: MPL-2.0
//
// Only for tests (MUS-011): `swift test --package-path .` here runs the audio
// graph of the music engine offline, without Flutter and without a device.
// The app links pa_media_session/Package.swift or the podspec instead.
import PackageDescription

let package = Package(
    name: "AudioOutput",
    platforms: [.iOS("13.0"), .macOS("11.0")],
    targets: [
        .target(
            name: "AudioOutput",
            path: "pa_media_session/Sources/pa_media_session",
            exclude: ["AudioOutputChannel.swift", "PaMediaSessionPlugin.swift"],
            sources: ["PulledAudioOutput.swift"]
        ),
        .testTarget(
            name: "AudioOutputTests",
            dependencies: ["AudioOutput"],
            path: "Tests/AudioOutputTests"
        ),
    ]
)
