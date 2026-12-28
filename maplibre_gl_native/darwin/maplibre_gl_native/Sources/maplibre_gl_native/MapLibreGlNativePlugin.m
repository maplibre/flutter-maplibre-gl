// Copyright 2024 Joscha Eckert (josxha) and MapLibre contributors.
// Adapted from flutter-maplibre (packages/maplibre_native/darwin), under the
// BSD 3-Clause License: https://github.com/maplibre/flutter-maplibre/blob/main/LICENSE

#import "MapLibreGlNativePlugin.h"

#import <CoreLocation/CoreLocation.h>
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurfaceRef.h>
#import <os/lock.h>

#include <stdlib.h>
#include <string.h>

/// The deepest ring the plugin takes. Dart asks for 3 slots.
enum { kMaxSlots = 8 };

/// Writes |message| into the caller's |error| buffer, when there is one.
static void WriteError(NSString *message, char *error, size_t error_size) {
  if (error == NULL || error_size == 0) return;
  strlcpy(error, message.UTF8String ?: "unknown error", error_size);
}

/// Runs |block| on the main thread and waits for it. Dart's UI thread is the
/// main thread when the platform and UI threads are merged, and then this runs
/// inline.
static void RunOnMain(dispatch_block_t block) {
  if (NSThread.isMainThread) {
    block();
  } else {
    dispatch_sync(dispatch_get_main_queue(), block);
  }
}

#pragma mark - Database

/// The Info.plist key with which an app moves the database of MapLibre iOS.
static NSString *const kDatabasePathKey = @"MLNOfflineStorageDatabasePath";

/// The database file of MapLibre iOS, as -[MLNOfflineStorage databaseURL]
/// finds it: the path under kDatabasePathKey, relative to the app's
/// resources, or else <Application Support>/<bundle id>/.mapbox/cache.db,
/// whose directory is excluded from backups. Creates the directory.
static NSString *_Nullable DatabasePath(void) {
  NSFileManager *files = NSFileManager.defaultManager;
  NSBundle *bundle = NSBundle.mainBundle;
  id custom = [bundle objectForInfoDictionaryKey:kDatabasePathKey];
  if ([custom isKindOfClass:[NSString class]]) {
    NSURL *url = [NSURL fileURLWithPath:[(NSString *)custom stringByStandardizingPath]
                            isDirectory:NO
                          relativeToURL:bundle.resourceURL];
    [files createDirectoryAtURL:url.URLByDeletingLastPathComponent
        withIntermediateDirectories:YES
                         attributes:nil
                              error:NULL];
    return url.absoluteURL.path;
  }
  NSURL *support = [files URLForDirectory:NSApplicationSupportDirectory
                                 inDomain:NSUserDomainMask
                        appropriateForURL:nil
                                   create:YES
                                    error:NULL];
  NSString *bundleId = bundle.bundleIdentifier;
  if (support == nil || bundleId == nil) return nil;
  NSURL *directory = [[support URLByAppendingPathComponent:bundleId isDirectory:YES]
      URLByAppendingPathComponent:@".mapbox"
                      isDirectory:YES];
  if (![files createDirectoryAtURL:directory
          withIntermediateDirectories:YES
                           attributes:nil
                                error:NULL]) {
    return nil;
  }
  // As MapLibre iOS: the cache can be downloaded again.
  [directory setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:NULL];
  return [directory URLByAppendingPathComponent:@"cache.db" isDirectory:NO].path;
}

const char *maplibre_gl_native_database_path(void) {
  static char *path = NULL;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSString *found = DatabasePath();
    if (found != nil) path = strdup(found.fileSystemRepresentation);
  });
  return path;
}

#pragma mark - Textures

/// A Flutter texture that shows the frames of a ring of IOSurfaces, which the
/// C library allocates and renders into through Metal. Flutter samples the
/// surface of the presented frame directly, without a copy: Dart keeps that
/// frame acquired, so MapLibre renders into the other surfaces, and releases
/// a frame it replaced once -isSlotInUse: reports that Flutter no longer
/// samples its slot.
@interface MLNGlNativeTexture : NSObject <FlutterTexture>

/// Makes the finished frame in |surface|, at |slot| of the ring |ring|, the
/// one Flutter shows next.
- (BOOL)presentRing:(uint32_t)ring
               slot:(uint32_t)slot
            surface:(IOSurfaceRef)surface
              error:(NSString *_Nullable *_Nonnull)error;

/// Whether Flutter may still sample |slot|: it is the presented slot, or one
/// of the last two that Flutter took.
- (BOOL)isSlotInUse:(uint32_t)slot;

@end

@implementation MLNGlNativeTexture {
  /// The current ring, and the pixel buffers of its surfaces by slot, which
  /// retain the surfaces. Dart's UI thread only.
  uint32_t _ring;
  CVPixelBufferRef _buffers[kMaxSlots];
  /// Guards the fields below, which Flutter's raster thread reads.
  os_unfair_lock _lock;
  /// The buffer of the presented frame, retained, and its slot, or -1.
  CVPixelBufferRef _latest;
  int64_t _latestSlot;
  /// The slot that Flutter took last, whose buffer it holds until it takes
  /// the next one, and the slot it took before, which a frame still on the
  /// GPU may read. Neither IOSurfaceIsInUse nor the use count see Flutter's
  /// reads: the ring's buffers keep every surface in use.
  int64_t _takenSlot;
  int64_t _previousTakenSlot;
}

- (instancetype)init {
  if ((self = [super init])) {
    _lock = OS_UNFAIR_LOCK_INIT;
    _latestSlot = -1;
    _takenSlot = -1;
    _previousTakenSlot = -1;
  }
  return self;
}

- (void)dealloc {
  [self releaseBuffers];
  if (_latest != NULL) CVPixelBufferRelease(_latest);
}

- (void)releaseBuffers {
  for (uint32_t i = 0; i < kMaxSlots; i++) {
    if (_buffers[i] != NULL) CVPixelBufferRelease(_buffers[i]);
    _buffers[i] = NULL;
  }
}

- (BOOL)presentRing:(uint32_t)ring
               slot:(uint32_t)slot
            surface:(IOSurfaceRef)surface
              error:(NSString *_Nullable *_Nonnull)error {
  if (slot >= kMaxSlots) {
    *error = [NSString stringWithFormat:@"Slot %u is beyond the ring", slot];
    return NO;
  }
  if (ring != _ring) {
    // The library replaced its surfaces. Flutter keeps showing the old
    // ring's buffer, which it retains, until a frame of the new ring is
    // presented, and samples none of the new slots yet.
    [self releaseBuffers];
    _ring = ring;
    os_unfair_lock_lock(&_lock);
    _latestSlot = -1;
    _takenSlot = -1;
    _previousTakenSlot = -1;
    os_unfair_lock_unlock(&_lock);
  }
  if (_buffers[slot] != NULL && CVPixelBufferGetIOSurface(_buffers[slot]) != surface) {
    // A surface the ring count missed. The cached buffer retains the old
    // surface, so the two can't share an address.
    CVPixelBufferRelease(_buffers[slot]);
    _buffers[slot] = NULL;
  }
  if (_buffers[slot] == NULL) {
    // The surfaces are BGRA8, the layout of Flutter's pixel buffer textures,
    // so Flutter samples the frames as MapLibre rendered them.
    CVReturn status =
        CVPixelBufferCreateWithIOSurface(kCFAllocatorDefault, surface, NULL, &_buffers[slot]);
    if (status != kCVReturnSuccess) {
      _buffers[slot] = NULL;
      *error = [NSString stringWithFormat:@"CVPixelBufferCreateWithIOSurface failed (%d)", status];
      return NO;
    }
  }
  // The frame's GPU writes completed before it became acquirable.
  CVPixelBufferRef buffer = CVPixelBufferRetain(_buffers[slot]);
  os_unfair_lock_lock(&_lock);
  CVPixelBufferRef previous = _latest;
  _latest = buffer;
  _latestSlot = slot;
  os_unfair_lock_unlock(&_lock);
  if (previous != NULL) CVPixelBufferRelease(previous);
  return YES;
}

- (BOOL)isSlotInUse:(uint32_t)slot {
  os_unfair_lock_lock(&_lock);
  const BOOL held = slot == _latestSlot || slot == _takenSlot || slot == _previousTakenSlot;
  os_unfair_lock_unlock(&_lock);
  return held;
}

// Runs on Flutter's raster thread. Flutter keeps the buffer it gets until it
// takes the next one.
- (CVPixelBufferRef _Nullable)copyPixelBuffer {
  os_unfair_lock_lock(&_lock);
  CVPixelBufferRef buffer = _latest;
  if (buffer != NULL) CVPixelBufferRetain(buffer);
  if (_latestSlot != _takenSlot) {
    _previousTakenSlot = _takenSlot;
    _takenSlot = _latestSlot;
  }
  os_unfair_lock_unlock(&_lock);
  return buffer;
}

@end

/// A texture without frames, which Flutter destroys as soon as it is
/// unregistered. See MLNGlNativeCacheFlusher.
@interface MLNGlNativeEmptyTexture : NSObject <FlutterTexture>
@end

@implementation MLNGlNativeEmptyTexture

- (CVPixelBufferRef _Nullable)copyPixelBuffer {
  return NULL;
}

@end

/// How long after the last texture went the plugin flushes Flutter's texture
/// cache, whose entries age out a second after their last use.
static const int64_t kTextureCacheFlushDelay = 2 * NSEC_PER_SEC;

#if TARGET_OS_IOS
/// How long the background task outlasts the flush.
static const int64_t kFlushTaskEndDelay = NSEC_PER_SEC;
#endif

/// Has Flutter flush the texture cache of an engine two seconds after the
/// last call of -schedule, by registering and unregistering an empty texture.
/// Flutter's Metal texture cache keeps the IOSurface of every frame it
/// sampled until a flush, and it flushes only when an external texture is
/// destroyed, right after the map's own texture went: a hidden app would keep
/// the surfaces of a released map, which on iOS counts against freezing it
/// rather than terminating it. Main thread only. Remove once Flutter flushes
/// on its own (https://github.com/flutter/flutter/issues/197663).
@interface MLNGlNativeCacheFlusher : NSObject

- (instancetype)initWithRegistry:(NSObject<FlutterTextureRegistry> *)registry;

/// Schedules the flush, replacing a pending one.
- (void)schedule;

@end

@implementation MLNGlNativeCacheFlusher {
  /// The engine's registry, which may go before a pending flush runs.
  __weak NSObject<FlutterTextureRegistry> *_registry;
  /// The number of calls to -schedule, so that only the last one flushes.
  uint64_t _generation;
#if TARGET_OS_IOS
  /// The background task that keeps the app awake until the flush ran, or
  /// UIBackgroundTaskInvalid.
  UIBackgroundTaskIdentifier _task;
#endif
}

- (instancetype)initWithRegistry:(NSObject<FlutterTextureRegistry> *)registry {
  if ((self = [super init])) {
    _registry = registry;
#if TARGET_OS_IOS
    _task = UIBackgroundTaskInvalid;
#endif
  }
  return self;
}

- (void)schedule {
  const uint64_t generation = ++_generation;
#if TARGET_OS_IOS
  if (_task == UIBackgroundTaskInvalid) {
    _task = [UIApplication.sharedApplication
        beginBackgroundTaskWithName:@"maplibre-gl-native-texture-cache-flush"
                  expirationHandler:^{
                    [self endTask];
                  }];
  }
#endif
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kTextureCacheFlushDelay),
                 dispatch_get_main_queue(), ^{
                   [self flush:generation];
                 });
}

- (void)flush:(uint64_t)generation {
  if (generation != _generation) return;
  NSObject<FlutterTextureRegistry> *registry = _registry;
  if (registry != nil) {
    const int64_t textureId = [registry registerTexture:[[MLNGlNativeEmptyTexture alloc] init]];
    [registry unregisterTexture:textureId];
  }
#if TARGET_OS_IOS
  // Flutter destroys the empty texture, and so flushes, on its raster thread
  // after unregisterTexture: returned. The task waits for that, best effort.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kFlushTaskEndDelay), dispatch_get_main_queue(),
                 ^{
                   if (generation == self->_generation) [self endTask];
                 });
#endif
}

#if TARGET_OS_IOS
- (void)endTask {
  if (_task == UIBackgroundTaskInvalid) return;
  [UIApplication.sharedApplication endBackgroundTask:_task];
  _task = UIBackgroundTaskInvalid;
}
#endif

@end

#pragma mark - Plugin

/// The key under which every engine publishes its plugin instance, the
/// plugin's name in the generated registrant.
static NSString *const kPluginKey = @"MapLibreGlNativePlugin";

static const MapLibreGlNativeSymbol kSymbols[] = {
    {"maplibre_gl_native_database_path", (void *)&maplibre_gl_native_database_path},
    {"maplibre_gl_native_create_texture", (void *)&maplibre_gl_native_create_texture},
    {"maplibre_gl_native_present_texture", (void *)&maplibre_gl_native_present_texture},
    {"maplibre_gl_native_texture_slot_in_use", (void *)&maplibre_gl_native_texture_slot_in_use},
    {"maplibre_gl_native_dispose_texture", (void *)&maplibre_gl_native_dispose_texture},
    {"maplibre_gl_native_location_start", (void *)&maplibre_gl_native_location_start},
    {"maplibre_gl_native_location_stop", (void *)&maplibre_gl_native_location_stop},
    {"maplibre_gl_native_heading_start", (void *)&maplibre_gl_native_heading_start},
    {"maplibre_gl_native_heading_stop", (void *)&maplibre_gl_native_heading_stop},
    {"maplibre_gl_native_location_last", (void *)&maplibre_gl_native_location_last},
    {NULL, NULL},
};

@interface MapLibreGlNativePlugin ()

- (instancetype)initWithRegistry:(NSObject<FlutterTextureRegistry> *)registry;

/// The texture registry of the plugin's engine, and the textures registered
/// there by id. Guarded by gLock.
@property(nonatomic, weak, readonly, nullable) NSObject<FlutterTextureRegistry> *registry;
@property(nonatomic, readonly) NSMutableDictionary<NSNumber *, MLNGlNativeTexture *> *textures;
/// Flushes the texture cache of the plugin's engine after textures went.
@property(nonatomic, readonly) MLNGlNativeCacheFlusher *cacheFlusher;

@end

// State shared by the C API, guarded by gLock. Dart calls the API on its UI
// thread, and the plugins register on the main thread.
static NSLock *gLock;
/// The plugins that the C API found so far, by engine id. A plugin lives as
/// long as its engine publishes it, so an engine id that a later engine
/// reuses finds no stale plugin.
static NSMapTable<NSNumber *, MapLibreGlNativePlugin *> *gPlugins;

/// The plugin that the engine |engine_id|, `PlatformDispatcher.instance.engineId`
/// of the calling isolate, published at registration. On iOS and macOS the id
/// is the engine's pointer, which is alive while that isolate calls. Called without
/// gLock, which the main thread may wait for.
static MapLibreGlNativePlugin *_Nullable FindPlugin(int64_t engine_id, char *error,
                                                    size_t error_size) {
  NSNumber *key = @(engine_id);
  [gLock lock];
  MapLibreGlNativePlugin *plugin = [gPlugins objectForKey:key];
  [gLock unlock];
  if (plugin != nil) return plugin;
  __block NSObject *published = nil;
  RunOnMain(^{
    FlutterEngine *engine = (__bridge FlutterEngine *)(void *)(intptr_t)engine_id;
    published = [engine valuePublishedByPlugin:kPluginKey];
  });
  // An engine that shuts down publishes NSNull.
  if (![published isKindOfClass:[MapLibreGlNativePlugin class]]) {
    WriteError(@"The maplibre_gl_native plugin is not registered.", error, error_size);
    return nil;
  }
  plugin = (MapLibreGlNativePlugin *)published;
  [gLock lock];
  [gPlugins setObject:plugin forKey:key];
  [gLock unlock];
  return plugin;
}

@implementation MapLibreGlNativePlugin

+ (void)initialize {
  if (self == [MapLibreGlNativePlugin class]) {
    gLock = [[NSLock alloc] init];
    gPlugins = [NSMapTable strongToWeakObjectsMapTable];
  }
}

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  // The engine keeps the instance it publishes, and Dart finds it there.
  [registrar publish:[[MapLibreGlNativePlugin alloc] initWithRegistry:[registrar textures]]];
}

+ (const MapLibreGlNativeSymbol *)symbols {
  return kSymbols;
}

- (instancetype)initWithRegistry:(NSObject<FlutterTextureRegistry> *)registry {
  if ((self = [super init])) {
    _registry = registry;
    _textures = [NSMutableDictionary dictionary];
    _cacheFlusher = [[MLNGlNativeCacheFlusher alloc] initWithRegistry:registry];
  }
  return self;
}

@end

int64_t maplibre_gl_native_create_texture(int64_t engine_id, char *error, size_t error_size) {
  MapLibreGlNativePlugin *plugin = FindPlugin(engine_id, error, error_size);
  if (plugin == nil) return -1;
  [gLock lock];
  NSObject<FlutterTextureRegistry> *registry = plugin.registry;
  [gLock unlock];
  if (registry == nil) {
    WriteError(@"The engine of the maplibre_gl_native plugin is gone.", error, error_size);
    return -1;
  }
  MLNGlNativeTexture *texture = [[MLNGlNativeTexture alloc] init];
  // Outside the lock, which the main thread may wait for.
  __block int64_t texture_id = -1;
  RunOnMain(^{
    texture_id = [registry registerTexture:texture];
  });
  [gLock lock];
  plugin.textures[@(texture_id)] = texture;
  [gLock unlock];
  return texture_id;
}

bool maplibre_gl_native_present_texture(int64_t engine_id, int64_t texture_id, uint32_t ring,
                                        uint32_t slot, void *surface, char *error,
                                        size_t error_size) {
  MapLibreGlNativePlugin *plugin = FindPlugin(engine_id, error, error_size);
  if (plugin == nil) return false;
  [gLock lock];
  MLNGlNativeTexture *texture = plugin.textures[@(texture_id)];
  NSString *message = nil;
  const BOOL presented = texture != nil && [texture presentRing:ring
                                                           slot:slot
                                                        surface:(IOSurfaceRef)surface
                                                          error:&message];
  NSObject<FlutterTextureRegistry> *registry = plugin.registry;
  [gLock unlock];
  if (!presented) {
    WriteError(message ?: [NSString stringWithFormat:@"No texture %lld", (long long)texture_id],
               error, error_size);
    return false;
  }
  // The engine only marks the texture dirty and schedules a frame, which is
  // safe from any thread.
  [registry textureFrameAvailable:texture_id];
  return true;
}

bool maplibre_gl_native_texture_slot_in_use(int64_t engine_id, int64_t texture_id,
                                            uint32_t slot) {
  MapLibreGlNativePlugin *plugin = FindPlugin(engine_id, NULL, 0);
  if (plugin == nil) return false;
  [gLock lock];
  MLNGlNativeTexture *texture = plugin.textures[@(texture_id)];
  const BOOL inUse = texture != nil && [texture isSlotInUse:slot];
  [gLock unlock];
  return inUse;
}

void maplibre_gl_native_dispose_texture(int64_t engine_id, int64_t texture_id) {
  MapLibreGlNativePlugin *plugin = FindPlugin(engine_id, NULL, 0);
  if (plugin == nil) return;
  [gLock lock];
  MLNGlNativeTexture *texture = plugin.textures[@(texture_id)];
  [plugin.textures removeObjectForKey:@(texture_id)];
  NSObject<FlutterTextureRegistry> *registry = plugin.registry;
  [gLock unlock];
  if (texture == nil) return;
  // The registry keeps the texture alive while Flutter may still copy it.
  RunOnMain(^{
    [registry unregisterTexture:texture_id];
    [plugin.cacheFlusher schedule];
  });
}

#pragma mark - Device location

/// The one Core Location manager of the FFI engine, which only the main thread
/// touches.
@interface MLNGlDeviceLocation : NSObject <CLLocationManagerDelegate>
@property(nonatomic, readonly) CLLocationManager *manager;
@property(nonatomic) MapLibreGlNativeLocationCallback locationCallback;
@property(nonatomic) MapLibreGlNativeHeadingCallback headingCallback;
/// Whether this object asked UIDevice for orientation changes, which it
/// reports only on request.
@property(nonatomic) BOOL watchesOrientation;
@end

@implementation MLNGlDeviceLocation

+ (instancetype)shared {
  static MLNGlDeviceLocation *shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    shared = [[MLNGlDeviceLocation alloc] init];
  });
  return shared;
}

- (instancetype)init {
  if ((self = [super init])) {
    _manager = [[CLLocationManager alloc] init];
    _manager.delegate = self;
#if TARGET_OS_IOS
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(deviceOrientationDidChange)
                                               name:UIDeviceOrientationDidChangeNotification
                                             object:nil];
#endif
  }
  return self;
}

- (void)startLocation {
  if (self.manager.authorizationStatus == kCLAuthorizationStatusNotDetermined) {
    // As MLNMapView does. It raises an exception without the key; a log is
    // enough here, and the updates never start.
    NSBundle *bundle = NSBundle.mainBundle;
    if ([bundle objectForInfoDictionaryKey:@"NSLocationWhenInUseUsageDescription"]
#if TARGET_OS_OSX
        // The key Apple documents for the Mac.
        || [bundle objectForInfoDictionaryKey:@"NSLocationUsageDescription"]
#endif
    ) {
      [self.manager requestWhenInUseAuthorization];
    } else {
      NSLog(@"maplibre_gl_native: the app's Info.plist has no location usage "
            @"description, so it can't use the location.");
    }
  }
  [self.manager startUpdatingLocation];
}

- (void)startHeading {
#if TARGET_OS_IOS
  if (!CLLocationManager.headingAvailable) return;
  if (!self.watchesOrientation) {
    self.watchesOrientation = YES;
    [UIDevice.currentDevice beginGeneratingDeviceOrientationNotifications];
  }
  [self deviceOrientationDidChange];
  [self.manager startUpdatingHeading];
#endif
}

- (void)stopHeading {
  self.headingCallback = NULL;
#if TARGET_OS_IOS
  [self.manager stopUpdatingHeading];
  if (self.watchesOrientation) {
    self.watchesOrientation = NO;
    [UIDevice.currentDevice endGeneratingDeviceOrientationNotifications];
  }
#endif
}

#if TARGET_OS_IOS
/// Headings are measured from the top of the screen as the user holds it.
- (void)deviceOrientationDidChange {
  switch (UIDevice.currentDevice.orientation) {
    case UIDeviceOrientationPortrait:
    case UIDeviceOrientationPortraitUpsideDown:
    case UIDeviceOrientationLandscapeLeft:
    case UIDeviceOrientationLandscapeRight:
      // The two enums share their values.
      self.manager.headingOrientation = (CLDeviceOrientation)UIDevice.currentDevice.orientation;
      break;
    default:
      break;
  }
}
#endif

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
  // The updates were already asked for; Core Location starts sending them
  // once the app has the authorization. Ask again in case it dropped them.
  if (self.locationCallback == NULL) return;
  const CLAuthorizationStatus status = manager.authorizationStatus;
  // macOS knows only "always": its two authorizations are the same.
  if (status == kCLAuthorizationStatusAuthorizedAlways
#if TARGET_OS_IOS
      || status == kCLAuthorizationStatusAuthorizedWhenInUse
#endif
  ) {
    [manager startUpdatingLocation];
    if (self.headingCallback != NULL) [self startHeading];
  }
}

- (void)locationManager:(CLLocationManager *)manager
     didUpdateLocations:(NSArray<CLLocation *> *)locations {
  MapLibreGlNativeLocationCallback callback = self.locationCallback;
  if (callback == NULL) return;
  for (CLLocation *location in locations) {
    callback(location.coordinate.latitude, location.coordinate.longitude, location.altitude,
             location.course, location.speed, location.horizontalAccuracy,
             location.verticalAccuracy, location.timestamp.timeIntervalSince1970 * 1000);
  }
}

#if TARGET_OS_IOS
- (void)locationManager:(CLLocationManager *)manager didUpdateHeading:(CLHeading *)heading {
  MapLibreGlNativeHeadingCallback callback = self.headingCallback;
  if (callback == NULL) return;
  callback(heading.trueHeading, heading.magneticHeading, heading.headingAccuracy, heading.x,
           heading.y, heading.z, heading.timestamp.timeIntervalSince1970 * 1000);
}
#endif

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
  // kCLErrorLocationUnknown is temporary and Core Location keeps trying; a
  // denial ends with a change of authorization.
}

@end

void maplibre_gl_native_location_start(MapLibreGlNativeLocationCallback callback,
                                       bool high_accuracy, double distance_filter) {
  RunOnMain(^{
    MLNGlDeviceLocation *location = [MLNGlDeviceLocation shared];
    location.manager.desiredAccuracy =
        high_accuracy ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters;
    location.manager.distanceFilter = distance_filter > 0 ? distance_filter : kCLDistanceFilterNone;
    location.locationCallback = callback;
    [location startLocation];
  });
}

void maplibre_gl_native_location_stop(void) {
  RunOnMain(^{
    MLNGlDeviceLocation *location = [MLNGlDeviceLocation shared];
    location.locationCallback = NULL;
    [location.manager stopUpdatingLocation];
  });
}

void maplibre_gl_native_heading_start(MapLibreGlNativeHeadingCallback callback) {
  RunOnMain(^{
    MLNGlDeviceLocation *location = [MLNGlDeviceLocation shared];
    location.headingCallback = callback;
    [location startHeading];
  });
}

void maplibre_gl_native_heading_stop(void) {
  RunOnMain(^{
    [[MLNGlDeviceLocation shared] stopHeading];
  });
}

bool maplibre_gl_native_location_last(double *out) {
  __block CLLocation *last;
  RunOnMain(^{
    last = [MLNGlDeviceLocation shared].manager.location;
  });
  if (last == nil || out == NULL) return false;
  out[0] = last.coordinate.latitude;
  out[1] = last.coordinate.longitude;
  out[2] = last.altitude;
  out[3] = last.course;
  out[4] = last.speed;
  out[5] = last.horizontalAccuracy;
  out[6] = last.verticalAccuracy;
  out[7] = last.timestamp.timeIntervalSince1970 * 1000;
  return true;
}
