#import "MWMRouter.h"
#import "MWMAlertViewController+CPP.h"
#import "MWMCoreRouterType.h"
#import "MWMFrameworkListener.h"
#import "MWMFrameworkObservers.h"
#import "MWMLocationHelpers.h"
#import "MWMLocationObserver.h"
#import "MWMMapViewControlsManager.h"
#import "MWMNavigationDashboardManager+Entity.h"
#import "MWMRoutePoint+CPP.h"
#import "MWMRoutingManager.h"
#import "MWMStorage+UI.h"
#import "MapsAppDelegate.h"
#import "SwiftBridge.h"

#include <CoreApi/ElevationProfileData+Core.h>
#include <CoreApi/Framework.h>
#include <CoreApi/RouteElevationPreviewData.h>
#include <CoreApi/StringUtils+Core.h>
#include <CoreApi/TrackInfo+Core.h>

#include "routing/routing_options.hpp"

#include "kml/type_utils.hpp"
#include "map/routing_mark.hpp"
#include "platform/local_country_file_utils.hpp"
#include "platform/localization.hpp"

#include <cmath>

using namespace routing;

namespace
{
bool s_mikshatDirectActive = false;
char const kMikshatBaseline[] = "mikshat-direct-baseline";
}


@interface MWMRouter () <MWMLocationObserver, MWMFrameworkRouteBuilderObserver>

@property(nonatomic) uint32_t routeManagerTransactionId;
@property(nonatomic) BOOL canAutoAddLastLocation;
@property(nonatomic) BOOL isRestoreProcessCompleted;
@property(strong, nonatomic) MWMRoutingOptions * routingOptions;

+ (MWMRouter *)router;

@end

@implementation MWMRouter

+ (BOOL)isMikshatDirectActive { return s_mikshatDirectActive; }

+ (MWMRoutePoint *)mikshatUserPosition
{
  if ([MWMLocationManager isLocationProhibited])
    return nil;
  // Use the position that drives the map arrow, never the viewport or a planned route point.
  auto const position = GetFramework().GetCurrentPosition();
  if (!position || !std::isfinite(position->x) || !std::isfinite(position->y))
    return nil;
  CLLocationCoordinate2D const coordinate =
      CLLocationCoordinate2DMake(mercator::YToLat(position->y), mercator::XToLon(position->x));
  if (!CLLocationCoordinate2DIsValid(coordinate))
    return nil;

  RouteMarkData start;
  start.m_position = *position;
  start.m_pointType = RouteMarkType::Start;
  start.m_isMyPosition = true;
  start.m_title = L(@"p2p_your_location").UTF8String;
  return [[MWMRoutePoint alloc] initWithRouteMarkData:start];
}

+ (void)beginMikshatDirectFrom:(CLLocationCoordinate2D)origin to:(CLLocationCoordinate2D)destination
{
  if (s_mikshatDirectActive || !CLLocationCoordinate2DIsValid(origin) || !CLLocationCoordinate2DIsValid(destination))
    return;
  std::vector<m2::PointD> points = {mercator::FromLatLon(origin.latitude, origin.longitude),
                                  mercator::FromLatLon(destination.latitude, destination.longitude)};
  df::DrapeApiLineData line(points, dp::Color(25, 130, 245, 255));
  line.Width(12.0f);
  GetFramework().GetDrapeApi().AddLine(kMikshatBaseline, line);
  s_mikshatDirectActive = true;
  GetFramework().SetRulerDestinationPolicy(true, true);
  GetFramework().GetRoutingManager().SetPreserveRulerCamera(true);

  auto & routingManager = GetFramework().GetRoutingManager();
  auto const routePoints = routingManager.GetRoutePoints();
  bool matchesOrigin = false;
  for (auto const & point : routePoints)
    if (point.m_pointType == RouteMarkType::Start)
      matchesOrigin = point.m_isMyPosition && point.m_position.EqualDxDy(points.front(), mercator::kPointEqualityEps);
  if (!matchesOrigin && GetFramework().GetCurrentPosition())
  {
    RouteMarkData start;
    start.m_position = points.front();
    start.m_pointType = RouteMarkType::Start;
    start.m_isMyPosition = true;
    start.m_title = L(@"p2p_your_location").UTF8String;
    // Set the camera/destination policy above before rebuilding the purple line.
    if (routingManager.AddRoutePoint(std::move(start), false /* optimize */))
      routingManager.BuildRoute();
  }
}

+ (void)endMikshatDirect
{
  if (!s_mikshatDirectActive)
    return;
  s_mikshatDirectActive = false;
  GetFramework().SetRulerDestinationPolicy(true, false);
  GetFramework().GetRoutingManager().SetPreserveRulerCamera(false);
  GetFramework().GetDrapeApi().RemoveLine(kMikshatBaseline);
}

+ (void)restoreMikshatDestination:(CLLocationCoordinate2D)coordinate title:(NSString *)title
{
  if (!CLLocationCoordinate2DIsValid(coordinate) || [self isRoutingActive] || [self pointsCount] != 0)
    return;
  GetFramework().ShowPointSelection(mercator::FromLatLon(coordinate.latitude, coordinate.longitude),
                                    title ? title.UTF8String : "");
}


+ (MWMRouter *)router
{
  static MWMRouter * router;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{ router = [[self alloc] initRouter]; });
  return router;
}

+ (BOOL)hasRouteAltitude
{
  switch ([self type])
  {
  case MWMRouterTypeVehicle:
  case MWMRouterTypePublicTransport:
  case MWMRouterTypeRuler: return NO;
  case MWMRouterTypePedestrian:
  case MWMRouterTypeBicycle: return GetFramework().GetRoutingManager().HasRouteAltitude();
  }
}

+ (RouteElevationPreviewData *)routeElevationProfileData
{
  if (![self hasRouteAltitude])
    return nil;

  ElevationInfo elevationInfo;
  if (!GetFramework().GetRoutingManager().GetRouteElevationInfo(elevationInfo))
    return nil;

  auto const altitudesInfo = elevationInfo.CalculateAltitudesInfo(ElevationInfo::kDefThresholdMWM);
  // Uniform profiles can be fallback values when elevation data is unavailable.
  if (altitudesInfo.m_maxAltitude == altitudesInfo.m_minAltitude)
    return nil;

  TrackStatistics trackStatistics;
  trackStatistics.m_ascent = altitudesInfo.GetTotalAscent();
  trackStatistics.m_descent = altitudesInfo.GetTotalDescent();
  trackStatistics.m_maxElevation = altitudesInfo.m_maxAltitude;
  trackStatistics.m_minElevation = altitudesInfo.m_minAltitude;

  TrackInfo * trackInfo = [[TrackInfo alloc] initWithTrackStatistics:trackStatistics];
  ElevationProfileData * profileData = [[ElevationProfileData alloc] initWithTrackId:kml::kInvalidTrackId
                                                                       elevationInfo:elevationInfo];
  return [[RouteElevationPreviewData alloc] initWithTrackInfo:trackInfo elevationInfo:profileData];
}

+ (void)setRouteElevationActivePointDistance:(double)distance
{
  auto & framework = GetFramework();
  if (framework.GetDrapeEngine() == nullptr)
    return;

  auto const point = framework.GetRoutingManager().GetRoutePointAtDistance(distance);
  if (!point)
    return;

  framework.GetDrapeEngine()->SelectObject(df::SelectionShape::ESelectedObject::OBJECT_TRACK, *point, FeatureID(),
                                           false /* isAnim */, false /* isGeometrySelectionAllowed */,
                                           true /* isSelectionShapeVisible */);
}

+ (void)resetRouteElevationActivePoint
{
  auto & framework = GetFramework();
  if (!framework.HasPlacePageInfo())
    framework.DeactivateMapSelectionCircle(false /* restoreViewport */);
}

+ (void)saveRouteAsTrack
{
  GetFramework().SaveRoute();
}

+ (void)startRouting
{
  [self start];
}

+ (void)stopRouting
{
  [self stop:YES];
}

+ (BOOL)isRoutingActive
{
  return GetFramework().GetRoutingManager().IsRoutingActive();
}
+ (BOOL)isRouteBuilt
{
  return GetFramework().GetRoutingManager().IsRouteBuilt();
}
+ (BOOL)isRouteFinished
{
  return GetFramework().GetRoutingManager().IsRouteFinished();
}
+ (BOOL)isRouteRebuildingOnly
{
  return GetFramework().GetRoutingManager().IsRouteRebuildingOnly();
}
+ (BOOL)isOnRoute
{
  return GetFramework().GetRoutingManager().IsRoutingFollowing();
}
+ (BOOL)isRouteValid
{
  return GetFramework().GetRoutingManager().IsRouteValid();
}

+ (BOOL)isSpeedCamLimitExceeded
{
  return GetFramework().GetRoutingManager().IsSpeedCamLimitExceeded();
}

+ (NSArray<MWMRoutePoint *> *)points
{
  NSMutableArray<MWMRoutePoint *> * points = [@[] mutableCopy];
  auto const routePoints = GetFramework().GetRoutingManager().GetRoutePoints();
  for (auto const & routePoint : routePoints)
    [points addObject:[[MWMRoutePoint alloc] initWithRouteMarkData:routePoint]];
  return [points copy];
}

+ (NSInteger)pointsCount
{
  return GetFramework().GetRoutingManager().GetRoutePointsCount();
}
+ (MWMRoutePoint *)startPoint
{
  auto const routePoints = GetFramework().GetRoutingManager().GetRoutePoints();
  if (routePoints.empty())
    return nil;
  auto const & routePoint = routePoints.front();
  if (routePoint.m_pointType == RouteMarkType::Start)
    return [[MWMRoutePoint alloc] initWithRouteMarkData:routePoint];
  return nil;
}

+ (MWMRoutePoint *)finishPoint
{
  auto const routePoints = GetFramework().GetRoutingManager().GetRoutePoints();
  if (routePoints.empty())
    return nil;
  auto const & routePoint = routePoints.back();
  if (routePoint.m_pointType == RouteMarkType::Finish)
    return [[MWMRoutePoint alloc] initWithRouteMarkData:routePoint];
  return nil;
}

+ (void)enableAutoAddLastLocation:(BOOL)enable
{
  [MWMRouter router].canAutoAddLastLocation = enable;
}

+ (BOOL)canAddIntermediatePoint
{
  return NO;
}

+ (BOOL)isRoutePointsLimitReached
{
  // Unlike canAddIntermediatePoint, this also works before routing becomes active.
  return GetFramework().GetRoutingManager().GetRoutePointsCount() >= 2;
}

- (instancetype)initRouter
{
  self = [super init];
  if (self)
  {
    self.routeManagerTransactionId = RoutingManager::InvalidRoutePointsTransactionId();
    [MWMLocationManager addObserver:self];
    [MWMFrameworkListener addObserver:self];
    _canAutoAddLastLocation = YES;
    _routingOptions = [[MWMRoutingOptions alloc] initWithRouterType:MWMRouter.type];
    _isRestoreProcessCompleted = NO;
  }
  return self;
}

+ (void)subscribeToEvents
{
  [MWMFrameworkListener addObserver:[MWMRouter router]];
  [MWMLocationManager addObserver:[MWMRouter router]];
}

+ (void)unsubscribeFromEvents
{
  [MWMFrameworkListener removeObserver:[MWMRouter router]];
  [MWMLocationManager removeObserver:[MWMRouter router]];
}

+ (void)setType:(MWMRouterType)type
{
  if (s_mikshatDirectActive)
    return;
  if (type == self.type)
    return;

  [self doStop:NO];
  GetFramework().GetRoutingManager().SetRouter(coreRouterType(type));
}

+ (MWMRouterType)type
{
  return routerType(GetFramework().GetRoutingManager().GetRouter());
}

+ (NSString *)stringFromRouterType:(MWMRouterType)type
{
  return ToNSString(ToString(coreRouterType(type)).c_str());
}

+ (void)disableFollowMode
{
  GetFramework().GetRoutingManager().DisableFollowMode();
}
+ (void)enableTurnNotifications:(BOOL)active
{
  GetFramework().GetRoutingManager().EnableTurnNotifications(active);
}

+ (BOOL)areTurnNotificationsEnabled
{
  return GetFramework().GetRoutingManager().AreTurnNotificationsEnabled();
}

+ (void)setTurnNotificationsLocale:(NSString *)locale
{
  GetFramework().GetRoutingManager().SetTurnNotificationsLocale(locale.UTF8String);
}

+ (NSArray<NSString *> *)turnNotifications
{
  NSMutableArray<NSString *> * turnNotifications = [@[] mutableCopy];
  std::vector<std::string> notifications;
  auto announceStreets = [NSUserDefaults.standardUserDefaults boolForKey:@"UserDefaultsNeedToEnableStreetNamesTTS"];
  GetFramework().GetRoutingManager().GenerateNotifications(notifications, announceStreets);

  for (auto const & text : notifications)
    [turnNotifications addObject:@(text.c_str())];
  return [turnNotifications copy];
}

+ (void)removePointAndRebuild:(MWMRoutePoint *)point
{
  if (s_mikshatDirectActive)
    return;
  if (!point)
    return;
  if ([self pointsCount] == 1)
  {
    [self stopRouting];
    return;
  }
  RouteMarkData pt = point.routeMarkData;
  GetFramework().GetRoutingManager().RemoveRoutePoint(pt.m_pointType, pt.m_intermediateIndex);
  [[MWMNavigationDashboardManager sharedManager] onRoutePointsUpdated];
  [self rebuildWithBestRouter:NO];
}

+ (void)replacePointAndRebuild:(MWMRoutePoint *)point withPoint:(MWMRoutePoint *)newPoint
{
  if (s_mikshatDirectActive)
    return;
  if (!point)
  {
    NSAssert(NO, @"Source point can not be nil");
    return;
  }
  if (!newPoint)
  {
    NSAssert(NO, @"Target point can not be nil");
    return;
  }
  if (point.type == MWMRoutePointTypeStart)
  {
    [self buildFromPoint:newPoint bestRouter:NO];
    return;
  }
  if (point.type == MWMRoutePointTypeFinish)
  {
    // Destination setup can add the current location when this is the only route point.
    [self buildToPoint:newPoint bestRouter:NO];
    return;
  }

  auto & routingManager = GetFramework().GetRoutingManager();
  if (point.type == MWMRoutePointTypeIntermediate)
    return;
  RouteMarkData pt = point.routeMarkData;
  RouteMarkData newPt = newPoint.routeMarkData;
  routingManager.ReplaceRoutePoint(pt.m_pointType, pt.m_intermediateIndex, std::move(newPt));
  [[MWMNavigationDashboardManager sharedManager] onRoutePointsUpdated];
  [self rebuildWithBestRouter:NO];
}

+ (void)reverseRoute
{
  if (s_mikshatDirectActive)
    return;
  if (!GetFramework().GetRoutingManager().ReverseRoutePoints())
    return;
  [self rebuildWithBestRouter:NO];
}

+ (void)removePoints
{
  if (s_mikshatDirectActive)
    return;
  GetFramework().GetRoutingManager().RemoveRoutePoints();
}

+ (void)addPoint:(MWMRoutePoint *)point
{
  if (s_mikshatDirectActive && (!point || point.type != MWMRoutePointTypeStart || !point.isMyPosition))
    return;
  if (!point)
  {
    NSAssert(NO, @"Point can not be nil");
    return;
  }

  if (point.type == MWMRoutePointTypeIntermediate)
    return;
  RouteMarkData pt = point.routeMarkData;
  GetFramework().GetRoutingManager().AddRoutePoint(std::move(pt), RoutingOptions::LoadRouteOptimizationFromSettings());
  [[MWMNavigationDashboardManager sharedManager] onRoutePointsUpdated];
}

+ (void)continueRouteToPointAndRebuild:(MWMRoutePoint *)point
{
  [self buildToPoint:point bestRouter:NO];
}

+ (void)addPointAndRebuild:(MWMRoutePoint *)point
{
  if (s_mikshatDirectActive && (!point || point.type != MWMRoutePointTypeStart || !point.isMyPosition))
    return;
  if (!point)
    return;
  [self addPoint:point];
  [self rebuildWithBestRouter:NO];
}

+ (void)buildFromPoint:(MWMRoutePoint *)startPoint bestRouter:(BOOL)bestRouter
{
  if (s_mikshatDirectActive)
    return;
  if (!startPoint)
    return;
  [self addPoint:startPoint];
  [self rebuildWithBestRouter:bestRouter];
}

+ (void)buildToPoint:(MWMRoutePoint *)finishPoint bestRouter:(BOOL)bestRouter
{
  if (s_mikshatDirectActive)
    return;
  if (!finishPoint)
    return;
  [self addPoint:finishPoint];
  if ([self router].canAutoAddLastLocation && ![self startPoint] && [self type] == MWMRouterTypeRuler)
  {
    if (MWMRoutePoint * start = [self mikshatUserPosition])
      [self addPoint:start];
  }
  else if ([self router].canAutoAddLastLocation && ![self startPoint] &&
           ![MWMLocationManager isLocationProhibited])
  {
    // Planning a car route must work from the same real arrow during weak reception,
    // even while the active-session accessor temporarily returns no fresh reading.
    MWMRoutePoint * start = [self mikshatUserPosition];
    if (!start)
      start = [[MWMRoutePoint alloc] initWithLastLocationAndType:MWMRoutePointTypeStart intermediateIndex:0];
    if (start)
      [self addPoint:start];
  }
  // The native prepare state keeps the chosen destination visible and lets the
  // user select an origin when GPS is unavailable or permission was denied.
  [self rebuildWithBestRouter:bestRouter];
}

+ (void)buildApiRouteWithType:(MWMRouterType)type
                   startPoint:(MWMRoutePoint *)startPoint
                  finishPoint:(MWMRoutePoint *)finishPoint
{
  if (s_mikshatDirectActive || !startPoint || !finishPoint)
    return;

  // Notify mark observers only after both endpoints have replaced the itinerary.
  {
    auto editSession = GetFramework().GetBookmarkManager().GetEditSession();
    [self doStop:YES];
    GetFramework().GetRoutingManager().SetRouter(coreRouterType(type));
    [self addPoint:startPoint];
    [self addPoint:finishPoint];
  }

  [self rebuildWithBestRouter:NO];
}

+ (void)rebuildWithBestRouter:(BOOL)bestRouter
{
  auto & rm = GetFramework().GetRoutingManager();
  // Switching from car to direct guidance must also work when the native GPS
  // accessor is temporarily empty but the map still has a valid user arrow.
  if (!s_mikshatDirectActive && self.type == MWMRouterTypeRuler &&
      [self router].canAutoAddLastLocation && ![self startPoint])
  {
    if (MWMRoutePoint * start = [self mikshatUserPosition])
      [self addPoint:start];
  }
  auto const previousPoints = rm.GetRoutePoints();
  for (auto it = previousPoints.rbegin(); it != previousPoints.rend(); ++it)
  {
    if (it->m_pointType == RouteMarkType::Intermediate)
      rm.RemoveRoutePoint(it->m_pointType, it->m_intermediateIndex);
  }
  auto const & points = rm.GetRoutePoints();
  auto const pointsCount = points.size();
  if (pointsCount < 2)
  {
    [self doStop:NO];
    [[MWMMapViewControlsManager manager] onRoutePrepare];
    return;
  }
  if (self.type != MWMRouterTypeVehicle && self.type != MWMRouterTypeRuler)
    self.type = MWMRouterTypeVehicle;

  [[MWMMapViewControlsManager manager] onRouteRebuild];
  rm.BuildRoute();
}

+ (void)start
{
  auto const doStart = ^{
    auto & rm = GetFramework().GetRoutingManager();
    auto const routePoints = rm.GetRoutePoints();
    if (routePoints.size() >= 2)
    {
      auto p1 = [[MWMRoutePoint alloc] initWithRouteMarkData:routePoints.front()];
      auto p2 = [[MWMRoutePoint alloc] initWithRouteMarkData:routePoints.back()];

      CLLocation * lastLocation = [MWMLocationManager lastLocation] ?: [MWMLocationManager lastKnownLocation];
      BOOL const hasKnownPosition = ![MWMLocationManager isLocationProhibited] &&
                                   (lastLocation || [self mikshatUserPosition]);
      if (p1.isMyPosition && hasKnownPosition)
      {
        [[MWMRoutingManager routingManager] startRoute];
        [[MWMMapViewControlsManager manager] onRouteStart];
      }
      else
      {
        // The route is not followed here, and only following saves the points, so save them for
        // restoreRouteIfNeeded.
        [self saveRoute];

        BOOL const needToRebuild = lastLocation && [MWMLocationManager isStarted] && !p2.isMyPosition;

        [[MWMAlertViewController activeAlertController]
            presentPoint2PointAlertWithOkBlock:^{
              [self buildFromPoint:[[MWMRoutePoint alloc] initWithLastLocationAndType:MWMRoutePointTypeStart
                                                                    intermediateIndex:0]
                        bestRouter:NO];
            }
                                 needToRebuild:needToRebuild];
      }
    }
  };

  if ([MWMSettings routingDisclaimerApproved])
  {
    doStart();
  }
  else
  {
    [[MWMAlertViewController activeAlertController] presentRoutingDisclaimerAlertWithOkBlock:^{
      doStart();
      [MWMSettings setRoutingDisclaimerApproved];
    }];
  }
}

+ (void)stop:(BOOL)removeRoutePoints
{
  // End transit previews even when quick actions stop without an active route.
  GetFramework().HideRouteTransitIfNeeded();
  GetFramework().DeactivateMapSelection();
  [self doStop:removeRoutePoints];
  [self hideNavigationMapControls];
  [MWMRouter router].canAutoAddLastLocation = YES;
}

+ (void)doStop:(BOOL)removeRoutePoints
{
  [self endMikshatDirect];
  [[MWMRoutingManager routingManager] stopRoutingAndRemoveRoutePoints:removeRoutePoints];
  if (removeRoutePoints)
    [[MWMRoutingManager routingManager] deleteSavedRoutePoints];
}

- (void)updateFollowingInfo
{
  if (![MWMRouter isRoutingActive])
    return;
  auto const & rm = GetFramework().GetRoutingManager();
  routing::FollowingInfo info;
  rm.GetRouteFollowingInfo(info);
  if (!info.IsValid())
    return;
  auto navManager = [MWMNavigationDashboardManager sharedManager];
  if ([MWMRouter type] == MWMRouterTypePublicTransport)
    [navManager updateTransitInfo:rm.GetTransitRouteInfo()];
  else
    [navManager updateFollowingInfo:info routePoints:[MWMRouter points] type:[MWMRouter type]];
}

#pragma mark - MWMLocationObserver

- (void)onLocationUpdate:(CLLocation *)location
{
  if (![MWMRouter isRoutingActive])
    return;
  auto tts = [MWMTextToSpeech tts];
  NSArray<NSString *> * turnNotifications = [MWMRouter turnNotifications];
  if ([MWMRouter isOnRoute] && tts.active)
  {
    [tts playTurnNotifications:turnNotifications];
    [tts playWarningSound];
  }

  [self updateFollowingInfo];
}

#pragma mark - MWMFrameworkRouteBuilderObserver

- (void)onRouteReady:(BOOL)hasWarnings
{
  self.routingOptions = [[MWMRoutingOptions alloc] initWithRouterType:MWMRouter.type];

  auto startPoint = [MWMRouter startPoint];
  if (!startPoint || !startPoint.isMyPosition)
    [MWMRouter disableFollowMode];

  [[MWMMapViewControlsManager manager] onRouteReady:hasWarnings];
  [self updateFollowingInfo];
}

- (void)processRouteBuilderEvent:(routing::RouterResultCode)code
                       countries:(storage::CountriesSet const &)absentCountries
{
  MWMMapViewControlsManager * mapViewControlsManager = [MWMMapViewControlsManager manager];
  switch (code)
  {
  case routing::RouterResultCode::NoError: [self onRouteReady:NO]; break;
  case routing::RouterResultCode::HasWarnings: [self onRouteReady:YES]; break;
  case routing::RouterResultCode::NeedMoreMaps:
    self.routingOptions = [[MWMRoutingOptions alloc] initWithRouterType:MWMRouter.type];
    [self presentDownloaderAlert:code countries:absentCountries];
    // NeedMoreMaps can arrive after a valid route is already built. In that case
    // the user may decline extra maps and still navigate along the current route.
    if (![MWMRouter isRouteValid])
      [[MWMNavigationDashboardManager sharedManager] onRouteError:L(@"routing_planning_error")];
    break;
  case routing::RouterResultCode::FileTooOld:
  case routing::RouterResultCode::RouteNotFound:
    self.routingOptions = [[MWMRoutingOptions alloc] initWithRouterType:MWMRouter.type];
    [self presentDownloaderAlert:code countries:absentCountries];
    [[MWMNavigationDashboardManager sharedManager] onRouteError:L(@"routing_planning_error")];
    break;
  case routing::RouterResultCode::Cancelled: [mapViewControlsManager onRoutePrepare]; break;
  case routing::RouterResultCode::StartPointNotFound:
  case routing::RouterResultCode::EndPointNotFound:
  case routing::RouterResultCode::NoCurrentPosition:
  case routing::RouterResultCode::PointsInDifferentMWM:
  case routing::RouterResultCode::InternalError:
  case routing::RouterResultCode::IntermediatePointNotFound:
  case routing::RouterResultCode::TransitRouteNotFoundNoNetwork:
  case routing::RouterResultCode::TransitRouteNotFoundTooLongPedestrian:
  case routing::RouterResultCode::RouteNotFoundRedressRouteError:
    [[MWMAlertViewController activeAlertController] presentAlert:code];
    [[MWMNavigationDashboardManager sharedManager] onRouteError:L(@"routing_planning_error")];
    break;
  }
}

- (void)processRouteBuilderProgress:(CGFloat)progress
{
  [[MWMNavigationDashboardManager sharedManager] setRouteBuilderProgress:progress];
}

- (void)processRouteRecommendation:(MWMRouterRecommendation)recommendation
{
  switch (recommendation)
  {
  case MWMRouterRecommendationRebuildAfterPointsLoading:
    [MWMRouter addPointAndRebuild:[[MWMRoutePoint alloc] initWithLastLocationAndType:MWMRoutePointTypeStart
                                                                   intermediateIndex:0]];
    break;
  }
}

#pragma mark - Alerts

- (void)presentDownloaderAlert:(routing::RouterResultCode)code countries:(storage::CountriesSet const &)countries
{
  MWMAlertViewController * activeAlertController = [MWMAlertViewController activeAlertController];
  if (!countries.empty())
  {
    [activeAlertController presentDownloaderAlertWithCountries:countries
        code:code
        cancelBlock:^{
          if (code != routing::RouterResultCode::NeedMoreMaps)
            [MWMRouter stopRouting];
        }
        downloadBlock:^(storage::CountriesVec const & downloadCountries, MWMVoidBlock onSuccess) {
          NSMutableArray * array = [NSMutableArray arrayWithCapacity:downloadCountries.size()];
          for (auto const & cid : downloadCountries)
            [array addObject:@(cid.c_str())];
          [[MWMStorage sharedStorage] downloadMaps:array onSuccess:onSuccess];
        }
        downloadCompleteBlock:^{ [MWMRouter rebuildWithBestRouter:NO]; }];
  }
  else if ([MWMRouter hasActiveDrivingOptions])
  {
    [activeAlertController
        presentDefaultAlertWithTitle:L(@"unable_to_calc_alert_title")
                             message:L(@"unable_to_calc_alert_subtitle")
                    rightButtonTitle:L(@"settings")
                     leftButtonTitle:L(@"cancel")
                   rightButtonAction:^{ [[MapViewController sharedController] openDrivingOptions]; }];
  }
  else
  {
    [activeAlertController presentAlert:code];
  }
}

#pragma mark - Save / Load route points

+ (void)saveRoute
{
  GetFramework().GetRoutingManager().SaveRoutePoints();
}

+ (void)saveRouteIfNeeded
{
  if ([self isOnRoute])
    [self saveRoute];
}

+ (void)restoreRouteIfNeeded
{
  // The unit-test profile deliberately disables Drape. It cannot restore a
  // saved route, so complete its bookkeeping instead of polling the main queue
  // forever for an engine that this profile will never create.
  if ([MapsAppDelegate isTestsEnvironment])
  {
    self.router.isRestoreProcessCompleted = YES;
    return;
  }

  if ([MapsAppDelegate theApp].isDrapeEngineCreated)
  {
    auto & rm = GetFramework().GetRoutingManager();
    if (rm.LoadRoutePoints())
      [self rebuildWithBestRouter:YES];
    self.router.isRestoreProcessCompleted = YES;
  }
  else
  {
    dispatch_async(dispatch_get_main_queue(), ^{ [self restoreRouteIfNeeded]; });
  }
}

+ (BOOL)isRestoreProcessCompleted
{
  return self.router.isRestoreProcessCompleted;
}

+ (BOOL)hasSavedRoute
{
  return GetFramework().GetRoutingManager().HasSavedRoutePoints();
}

+ (void)updateRoute
{
  MWMRoutingOptions * newOptions = [[MWMRoutingOptions alloc] initWithRouterType:MWMRouter.type];
  if ((self.isRoutingActive && !self.isOnRoute) && ![newOptions isEqual:[self router].routingOptions])
    [self rebuildWithBestRouter:YES];
}

+ (BOOL)hasActiveDrivingOptions
{
  return [[MWMRoutingOptions alloc] initWithRouterType:self.type].hasOptions;
}

+ (void)avoidRoadTypeAndRebuild:(MWMRoadType)type
{
  MWMRoutingOptions * options = [[MWMRoutingOptions alloc] initWithRouterType:MWMRouter.type];
  switch (type)
  {
  case MWMRoadTypeToll: options.avoidToll = YES; break;
  case MWMRoadTypeDirty: options.avoidDirty = YES; break;
  case MWMRoadTypeFerry: options.avoidFerry = YES; break;
  case MWMRoadTypeMotorway: options.avoidMotorway = YES; break;
  }
  [options save];
  [self rebuildWithBestRouter:YES];
}

+ (void)optimizeRoutePointsAndRebuild
{
  // The core keeps the approved order while following or in Ruler mode.
  if ([self isRoutingActive] && GetFramework().GetRoutingManager().OptimizeRoutePoints())
    [self rebuildWithBestRouter:NO];
}

+ (void)showNavigationMapControls
{
  [[MWMMapViewControlsManager manager] onRouteStart];
}

+ (void)hideNavigationMapControls
{
  [[MWMMapViewControlsManager manager] onRouteStop];
}

+ (void)restoreNavigationMapControlsFromCurrentState
{
  [self router].routingOptions = [[MWMRoutingOptions alloc] initWithRouterType:self.type];
  auto controls = [MWMMapViewControlsManager manager];
  auto & rm = GetFramework().GetRoutingManager();
  // CarPlay presentation can outlive its trip. Restore the core's current state without
  // rebuilding, starting guidance, changing the router, or adding a current-location point.
  if ([self isMikshatDirectActive])
  {
    [controls onRouteStop];
    return;
  }
  if (rm.IsRoutingFollowing())
  {
    [controls onRouteStart];
    [[self router] updateFollowingInfo];
    return;
  }
  if (rm.GetRoutePoints().empty())
  {
    [controls onRouteStop];
    return;
  }

  [controls onRoutePrepare];
  if (rm.IsRouteBuilding())
    [controls onRouteRebuild];
  else if (rm.IsRouteValid() && [self startPoint] && [self finishPoint])
  {
    BOOL hasWarnings = NO;
    if (rm.GetRouter() == RouterType::Vehicle)
    {
      auto const * route = rm.RoutingSession().GetRoute();
      for (auto const & segment : route->GetRouteSegments())
      {
        if (IsAvoidableRoadWarning(ChooseRoadWarning(segment.GetRoadTypes(), RouterType::Vehicle)))
        {
          hasWarnings = YES;
          break;
        }
      }
    }
    [controls onRouteReady:hasWarnings];
    [[self router] updateFollowingInfo];
  }
}

@end
