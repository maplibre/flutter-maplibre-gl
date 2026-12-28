// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "maplibre_gl",
    platforms: [
        .iOS("15.5"),
    ],
    products: [
        .library(name: "maplibre-gl", targets: ["maplibre_gl"])
    ],
    dependencies: [
        // maplibre_gl.podspec stays on 7.0.0, the last version on CocoaPods, so the Swift code
        // must build with both versions.
        .package(url: "https://github.com/maplibre/maplibre-gl-native-distribution.git", exact: "7.1.0"),
    ],
    targets: [
        .target(
            name: "maplibre_gl",
            dependencies: [
                "maplibre_gl_objc",
                .product(name: "MapLibre", package: "maplibre-gl-native-distribution")
            ]
        ),
        // Catches the Objective-C exceptions MapLibre raises, which Swift cannot.
        .target(name: "maplibre_gl_objc")
    ]
)
