// swift-tools-version: 5.9
// SPDX-License-Identifier: MPL-2.0
//
// The App Store variant of pa_store_billing (SUB-049). Flutter links this
// package (Swift Package Manager) through a symlink next to its
// FlutterFramework package; pa_store_billing.podspec next to this folder
// serves CocoaPods builds with the same sources.
import PackageDescription

let package = Package(
    name: "pa_store_billing",
    platforms: [.iOS("15.0")],
    products: [
        .library(name: "pa-store-billing", targets: ["pa_store_billing"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
    ],
    targets: [
        .target(
            name: "pa_store_billing",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ]
        ),
    ]
)
