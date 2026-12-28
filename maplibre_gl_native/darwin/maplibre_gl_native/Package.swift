// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "maplibre_gl_native",
    platforms: [
        // The deployment targets of the MapLibre Native C library.
        .iOS("15.0"),
        .macOS("14.3"),
    ],
    products: [
        .library(name: "maplibre-gl-native", targets: ["maplibre_gl_native"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework"),
    ],
    targets: [
        .target(
            name: "maplibre_gl_native",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ],
            cSettings: [
                .headerSearchPath("include/maplibre_gl_native"),
            ],
            linkerSettings: [
                .linkedFramework("CoreLocation"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOSurface"),
            ]
        ),
    ]
)
