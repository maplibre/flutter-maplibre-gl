// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/darwin), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#import <TargetConditionals.h>

#if TARGET_OS_OSX
#import <FlutterMacOS/FlutterMacOS.h>
#else
#import <Flutter/Flutter.h>
#endif

#import "maplibre_gl_native_api.h"

NS_ASSUME_NONNULL_BEGIN

/// The maplibre_gl_native plugin on iOS and macOS, which serves the C API in
/// maplibre_gl_native_api.h. Every engine registers an instance of its own,
/// which holds that engine's texture registry and textures.
@interface MapLibreGlNativePlugin : NSObject <FlutterPlugin>

/// The functions of the C API, ending with an entry whose name is NULL. Dart
/// calls this through the Objective-C runtime, which finds the class by name
/// even where the linker or strip dropped the C symbols. The table also keeps
/// the functions from dead stripping.
+ (const MapLibreGlNativeSymbol *)symbols;

@end

NS_ASSUME_NONNULL_END
