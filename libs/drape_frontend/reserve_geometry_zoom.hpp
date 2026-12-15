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

inline int ReserveGeometryZoom(feature::TypesHolder const & types, int zoom)
{
  if (zoom != 7 || types.GetGeomType() != feature::GeomType::Line)
    return zoom;

  static ftypes::BaseCheckerEx const reserves(
      {{"boundary", "national_park"}, {"boundary", "protected_area"}, {"leisure", "nature_reserve"}});
  return reserves(types) ? 8 : zoom;
}
}  // namespace df
