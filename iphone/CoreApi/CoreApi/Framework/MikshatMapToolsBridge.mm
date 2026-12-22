#import "MikshatMapToolsBridge.h"

#include "Framework.h"

#include "map/track.hpp"

#include "geometry/distance_on_sphere.hpp"
#include "geometry/mercator.hpp"

#include <cmath>

@implementation MikshatMapToolsBridge

+ (NSNumber *)currentBearingDegrees
{
  NSAssert(NSThread.isMainThread, @"Map tools must run on the main thread");
  if (IsFrameworkDestroyed())
    return nil;
  auto const & framework = GetFramework();
  auto const center = framework.GetVisiblePixelCenter();
  auto const a = mercator::ToLatLon(framework.P3dtoG(center));
  auto const b = mercator::ToLatLon(framework.P3dtoG(center + m2::PointD(0, -10)));
  double constexpr radians = 3.14159265358979323846 / 180;
  double const delta = (b.m_lon - a.m_lon) * radians;
  double const x = std::sin(delta) * std::cos(b.m_lat * radians);
  double const y = std::cos(a.m_lat * radians) * std::sin(b.m_lat * radians) -
                   std::sin(a.m_lat * radians) * std::cos(b.m_lat * radians) * std::cos(delta);
  double const bearing = std::atan2(x, y) / radians;
  return std::isfinite(bearing) ? @((bearing + 360.0) - 360.0 * std::floor((bearing + 360.0) / 360.0)) : nil;
}

+ (CLLocationCoordinate2D)coordinateAtPoint:(CGPoint)point contentScale:(CGFloat)contentScale
{
  NSAssert(NSThread.isMainThread, @"Map tools must run on the main thread");
  if (IsFrameworkDestroyed() || !std::isfinite(contentScale) || contentScale <= 0 ||
      !std::isfinite(point.x) || !std::isfinite(point.y))
    return kCLLocationCoordinate2DInvalid;
  auto const ll = mercator::ToLatLon(GetFramework().P3dtoG({point.x * contentScale, point.y * contentScale}));
  return CLLocationCoordinate2DMake(ll.m_lat, ll.m_lon);
}

+ (CGPoint)screenPointForCoordinate:(CLLocationCoordinate2D)coordinate contentScale:(CGFloat)contentScale
{
  NSAssert(NSThread.isMainThread, @"Map tools must run on the main thread");
  if (IsFrameworkDestroyed() || !CLLocationCoordinate2DIsValid(coordinate) ||
      !std::isfinite(contentScale) || contentScale <= 0)
    return CGPointMake(NAN, NAN);
  auto const point = GetFramework().GtoP3d(mercator::FromLatLon(coordinate.latitude, coordinate.longitude));
  return CGPointMake(point.x / contentScale, point.y / contentScale);
}

+ (NSNumber *)saveMeasuredTrackWithPoints:(NSArray<CLLocation *> *)points name:(NSString *)name
{
  NSAssert(NSThread.isMainThread, @"Map tools must run on the main thread");
  NSString * trimmedName = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (IsFrameworkDestroyed() || points.count < 2 || trimmedName.length == 0)
    return nil;

  kml::MultiGeometry::LineT line;
  line.reserve(points.count);
  double distance = 0;
  CLLocation * previous = nil;
  for (CLLocation * location in points)
  {
    auto const coordinate = location.coordinate;
    if (!CLLocationCoordinate2DIsValid(coordinate))
      return nil;
    if (previous)
    {
      double const segment = ms::DistanceOnEarth(previous.coordinate.latitude, previous.coordinate.longitude,
                                                coordinate.latitude, coordinate.longitude);
      if (!std::isfinite(segment) || segment <= 0.01)
        return nil;
      distance += segment;
    }
    // A drawn point has no measured altitude or sample time.
    line.emplace_back(mercator::FromLatLon(coordinate.latitude, coordinate.longitude), geometry::kInvalidAltitude);
    previous = location;
  }
  if (!std::isfinite(distance) || distance <= 0.01)
    return nil;

  auto & manager = GetFramework().GetBookmarkManager();
  if (manager.IsAsyncLoadingInProgress())
    return nil;
  auto const category = manager.LastEditedBMCategory();
  kml::TrackData data;
  kml::SetDefaultStr(data.m_name, trimmedName.UTF8String);
  data.m_geometry.m_lines.push_back(std::move(line));
  data.m_geometry.m_timestamps.emplace_back();
  data.m_layers.emplace_back();
  data.m_layers.back().m_color.m_rgba = 0x164E3FFF;
  data.m_timestamp = kml::TimestampClock::now();
  data.m_properties["mikshat:source"] = "measurement";
  auto session = manager.GetEditSession();
  auto const id = session.CreateTrack(std::move(data))->GetId();
  session.AttachTrack(id, category);
  return @(id);
}

@end
