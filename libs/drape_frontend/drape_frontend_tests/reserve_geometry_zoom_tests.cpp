#include "testing/testing.hpp"

#include "drape_frontend/reserve_geometry_zoom.hpp"

#include "indexer/classificator.hpp"
#include "indexer/classificator_loader.hpp"

namespace reserve_geometry_zoom_tests
{
UNIT_TEST(ReserveGeometryZoom_IndexScale)
{
  for (int zoom = 0; zoom <= 20; ++zoom)
    TEST_EQUAL(df::ReserveFeatureIndexZoom(zoom), zoom == 7 ? 8 : zoom, (zoom));
}

UNIT_TEST(ReserveGeometryZoom_ReserveAreasAndLines)
{
  classificator::Load();
  for (auto const type :
       {classif().GetTypeByPath({"boundary", "national_park"}), classif().GetTypeByPath({"boundary", "protected_area"}),
        classif().GetTypeByPath({"boundary", "protected_area", "1"}),
        classif().GetTypeByPath({"leisure", "nature_reserve"})})
  {
    for (auto const geom : {feature::GeomType::Point, feature::GeomType::Line, feature::GeomType::Area})
    {
      feature::TypesHolder types(geom);
      types.Add(type);
      for (int zoom = 0; zoom <= 20; ++zoom)
        TEST_EQUAL(df::ReserveGeometryZoom(types, zoom), zoom == 7 && geom != feature::GeomType::Point ? 8 : zoom,
                   (type, geom, zoom));
    }
  }
}

UNIT_TEST(ReserveGeometryZoom_OtherFeaturesUnchanged)
{
  classificator::Load();
  for (auto const type :
       {classif().GetTypeByPath({"highway", "track"}), classif().GetTypeByPath({"waterway", "stream"}),
        classif().GetTypeByPath({"boundary", "administrative", "2"})})
  {
    feature::TypesHolder types(feature::GeomType::Line);
    types.Add(type);
    for (int zoom = 0; zoom <= 20; ++zoom)
      TEST_EQUAL(df::ReserveGeometryZoom(types, zoom), zoom, (type, zoom));
  }
  TEST_EQUAL(df::ReserveGeometryZoom(feature::TypesHolder(feature::GeomType::Line), 7), 7, ());
}
UNIT_TEST(ReserveGeometryZoom_CountryFallbackKeepsOtherFeaturesAtTheirScale)
{
  classificator::Load();
  feature::TypesHolder reserve(feature::GeomType::Area);
  reserve.Add(classif().GetTypeByPath({"boundary", "protected_area"}));
  feature::TypesHolder road(feature::GeomType::Line);
  road.Add(classif().GetTypeByPath({"highway", "track"}));
  for (int zoom = 0; zoom <= 20; ++zoom)
  {
    TEST_EQUAL(df::NeedsCountryReserves(zoom), zoom >= 7 && zoom <= 9, (zoom));
    TEST_EQUAL(df::ReserveGeometryZoom(reserve, zoom, true), zoom >= 7 && zoom <= 9 ? 10 : zoom, (zoom));
    TEST_EQUAL(df::ReserveGeometryZoom(road, zoom, true), zoom, (zoom));
  }
}

}  // namespace reserve_geometry_zoom_tests
