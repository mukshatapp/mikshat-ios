#import "MWMMapImageryBridge.h"

#include "Framework.h"
#include "geometry/mercator.hpp"

@implementation MWMMapImageryBridge

+ (BOOL)setEphemeralTemplate:(NSString *)url bundleIdentifier:(NSString *)bundleIdentifier
{
  NSAssert(NSThread.isMainThread, @"Map imagery is updated on the main thread");
  if (IsFrameworkDestroyed())
    return NO;
  return GetFramework().SetEphemeralBackgroundTiles(url.UTF8String, bundleIdentifier.UTF8String);
}

+ (void)clearEphemeralTiles
{
  NSAssert(NSThread.isMainThread, @"Map imagery is updated on the main thread");
  if (IsFrameworkDestroyed())
    return;
  GetFramework().ClearEphemeralBackgroundTiles();
}

+ (NSArray<NSNumber *> *)viewportBounds
{
  NSAssert(NSThread.isMainThread, @"Map imagery is updated on the main thread");
  if (IsFrameworkDestroyed())
    return @[];
  auto const rect = mercator::ToLatLon(GetFramework().GetCurrentViewport());
  return @[@(rect.minY()), @(rect.minX()), @(rect.maxY()), @(rect.maxX())];
}

@end
