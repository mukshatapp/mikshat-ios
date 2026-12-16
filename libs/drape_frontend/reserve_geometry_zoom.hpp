#pragma once

#include "indexer/feature_data.hpp"
#include "indexer/ftypes_matcher.hpp"

namespace df
{
// Existing maps may omit reserve borders from the zoom-7 spatial index.
// Styling still uses the actual tile zoom, so other zoom-8 details stay hidden.
inline int ReserveFeatureIndexZoom(int zoom)
{
  return zoom == 7 ? 8 : zoom;
}

inline bool IsReserve(feature::TypesHolder const & types)
{
  static ftypes::BaseCheckerEx const reserves(
      {{"boundary", "national_park"}, {"boundary", "protected_area"}, {"leisure", "nature_reserve"}});
  return reserves(types);
}

inline bool NeedsCountryReserves(int zoom)
{
  return zoom >= 7 && zoom < 10;
}

inline int ReserveGeometryZoom(feature::TypesHolder const & types, int zoom, bool isCountry = false)
{
  if (types.GetGeomType() == feature::GeomType::Point || !IsReserve(types))
    return zoom;
  if (isCountry && NeedsCountryReserves(zoom))
    return 10;
  return zoom == 7 ? 8 : zoom;
}
}  // namespace df
