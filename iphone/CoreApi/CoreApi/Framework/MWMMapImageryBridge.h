#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_NAME(MapImageryBridge)
@interface MWMMapImageryBridge : NSObject
+ (BOOL)setEphemeralTemplate:(NSString *)url bundleIdentifier:(NSString *)bundleIdentifier;
+ (void)clearEphemeralTiles;
/// Current visible map bounds as south, west, north, east (WGS84 degrees).
+ (NSArray<NSNumber *> *)viewportBounds;
@end

NS_ASSUME_NONNULL_END
