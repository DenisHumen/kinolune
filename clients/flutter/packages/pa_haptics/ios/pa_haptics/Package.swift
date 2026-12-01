// swift-tools-version: 5.9
// SPDX-License-Identifier: MPL-2.0
//
// pa_haptics (UI-062): the iPhone side of the haptics service — Core Haptics
// patterns on the Taptic Engine and UIFeedbackGenerator. Flutter links this
// package (Swift Package Manager) through a symlink next to its
// FlutterFramework package; pa_haptics.podspec next to this folder serves
// CocoaPods builds with the same sources.
import PackageDescription

let package = Package(
    name: "pa_haptics",
    platforms: [.iOS("13.0")],
    products: [
        .library(name: "pa-haptics", targets: ["pa_haptics"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
    ],
    targets: [
        .target(
            name: "pa_haptics",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ]
        ),
    ]
)
