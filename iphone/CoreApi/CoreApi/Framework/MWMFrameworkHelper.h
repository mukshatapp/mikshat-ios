#import <CoreLocation/CoreLocation.h>
#import <UIKit/UIKit.h>

#import "MWMTypes.h"

@class MWMMapSearchResult;
@class PlacePageTrackSelectionData;
@class TrackInfo;
@class ElevationProfileData;

typedef NS_ENUM(NSUInteger, MWMZoomMode) {
  MWMZoomModeIn = 0,
  MWMZoomModeOut
};

typedef NS_ENUM(NSInteger, ProductsPopupCloseReason) {
  ProductsPopupCloseReasonClose,
  ProductsPopupCloseReasonSelectProduct,
  ProductsPopupCloseReasonAlreadyDonated,
  ProductsPopupCloseReasonRemindLater
};

NS_ASSUME_NONNULL_BEGIN

typedef void (^SearchInDownloaderCompletions)(NSArray<MWMMapSearchResult *> * results, BOOL finished);
typedef void (^TrackRecordingUpdatedHandler)(TrackInfo * _Nonnull trackInfo);

@protocol TrackRecorder

+ (void)startTrackRecording;
+ (void)setTrackRecordingUpdateHandler:(TrackRecordingUpdatedHandler _Nullable)trackRecordingDidUpdate;
+ (void)stopTrackRecording;
+ (void)discardTrackRecording;
+ (void)saveTrackRecordingWithName:(nonnull NSString *)name;
+ (BOOL)isTrackRecordingEnabled;
+ (BOOL)isTrackRecordingEmpty;
+ (ElevationProfileData * _Nullable)trackRecordingElevationInfo;

@end

@class ProductsConfiguration;
@class Product;

@protocol ProductsManager <NSObject>

+ (nullable ProductsConfiguration *)getProductsConfiguration;
+ (void)didCloseProductsPopupWithReason:(ProductsPopupCloseReason)reason;
+ (void)didSelectProduct:(Product *)product;

@end

NS_SWIFT_NAME(FrameworkHelper)
@interface MWMFrameworkHelper : NSObject <TrackRecorder, ProductsManager>

+ (void)processFirstLaunch:(BOOL)hasLocation;
+ (void)setVisibleViewport:(CGRect)rect scaleFactor:(CGFloat)scale;
+ (void)setMapFontScaleFactor:(double)scaleFactor;
+ (void)setTheme:(MWMTheme)theme;
+ (MWMDayTime)daytimeAtLocation:(nullable CLLocation *)location;
+ (void)createFramework;
/// Returns YES after the C++ Framework was destroyed during app termination.
+ (BOOL)isFrameworkDestroyed;
/// Activates one of the four bundled offline supplementary maps.
+ (BOOL)setSupplementaryMap:(NSString *)mapName enabled:(BOOL)enabled NS_SWIFT_NAME(setSupplementaryMap(_:enabled:));
+ (MWMMarkID)invalidBookmarkId;
+ (MWMMarkGroupID)invalidCategoryId;
+ (void)zoomMap:(MWMZoomMode)mode;
+ (void)moveMap:(UIOffset)offset;
+ (void)scrollMapToDistanceX:(double)x andY:(double)y;
+ (void)deactivateMapSelection;
+ (void)showRouteTransit:(uint32_t)relId;
+ (NSString *)activeTransitRouteRef;
+ (void)switchMyPositionMode;
+ (void)stopLocationFollow;
+ (NSArray<NSString *> *)obtainLastSearchQueries;
+ (void)rotateMap:(double)azimuth animated:(BOOL)isAnimated;
+ (void)updatePositionArrowOffset:(BOOL)useDefault offset:(int)offsetY;
+ (int64_t)dataVersion;
+ (void)searchInDownloader:(NSString *)query
               inputLocale:(NSString *)locale
                completion:(SearchInDownloaderCompletions)completion;
+ (BOOL)canEditMapAtViewportCenter;
+ (BOOL)canEditMapAtMercatorPoint:(CGPoint)point;
+ (void)startChoosePositionModeWithEnableBounds:(BOOL)enableBounds
                        initialMercatorPosition:(nullable NSValue *)initialMercatorPosition
                           shouldChangeViewport:(BOOL)shouldChangeViewport;
+ (void)stopChoosePositionMode;
+ (CGPoint)mercatorViewportCenter;
/// Returns a formatted nearby address, or nil when none is available.
+ (nullable NSString *)addressAtMercatorPoint:(CGPoint)point NS_SWIFT_NAME(address(at:));
+ (void)showOnMap:(MWMMarkGroupID)categoryId;
+ (void)showBookmark:(MWMMarkID)bookmarkId;
+ (void)showTrack:(MWMTrackID)trackId;
+ (void)selectTrackCandidate:(PlacePageTrackSelectionData *)trackSelection;
+ (void)updatePlacePageData;
+ (void)updateAfterDeleteBookmark;
+ (int)currentZoomLevel;
/// Clockwise screen-up bearing from true north, obtained from the engine projection.
@property(class, nonatomic, readonly, nullable) NSNumber * mikshatMapBearing;
+ (CLLocationCoordinate2D)mikshatCoordinateAtPoint:(CGPoint)point contentScale:(CGFloat)scale NS_SWIFT_NAME(mikshatCoordinate(at:contentScale:));
+ (CGPoint)mikshatScreenPoint:(CLLocationCoordinate2D)coordinate contentScale:(CGFloat)scale NS_SWIFT_NAME(mikshatScreenPoint(for:contentScale:));
+ (BOOL)needUpdateForRoutes;

+ (BOOL)canShowRateUsRequest;
+ (void)didShowRateUsRequest;

@end

NS_ASSUME_NONNULL_END
