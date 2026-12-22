#import <CoreLocation/CoreLocation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Coordinates use the map rendering view's bounds and contentScaleFactor, not UIScreen.scale.
@interface MikshatMapToolsBridge : NSObject

/// Clockwise bearing of the map's screen-up direction from true north, or nil during teardown.
@property(class, nonatomic, readonly, nullable) NSNumber * currentBearingDegrees;

+ (CLLocationCoordinate2D)coordinateAtPoint:(CGPoint)point
                             contentScale:(CGFloat)contentScale NS_SWIFT_NAME(coordinate(at:contentScale:));
+ (CGPoint)screenPointForCoordinate:(CLLocationCoordinate2D)coordinate
                      contentScale:(CGFloat)contentScale NS_SWIFT_NAME(screenPoint(for:contentScale:));

/// Creates and attaches a new manual track in the existing bookmark store. Never touches the recorder.
/// Returns nil if input is invalid or bookmarks are still loading.
+ (nullable NSNumber *)saveMeasuredTrackWithPoints:(NSArray<CLLocation *> *)points
                                             name:(NSString *)name NS_SWIFT_NAME(saveMeasuredTrack(points:name:));

@end

NS_ASSUME_NONNULL_END
