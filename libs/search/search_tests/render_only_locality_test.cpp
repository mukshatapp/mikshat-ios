#include "testing/testing.hpp"

#include "generator/generator_tests_support/test_feature.hpp"
#include "generator/generator_tests_support/test_mwm_builder.hpp"
#include "generator/generator_tests_support/test_with_classificator.hpp"

#include "search/categories_cache.hpp"
#include "search/cities_boundaries_table.hpp"
#include "search/locality_finder.hpp"

#include "indexer/data_source.hpp"

#include "platform/local_country_file.hpp"
#include "platform/local_country_file_utils.hpp"

#include "coding/files_container.hpp"

#include "base/cancellable.hpp"
#include "base/scope_guard.hpp"

#include "defines.hpp"

namespace render_only_locality_test
{
using generator::tests_support::TestWithClassificator;

UNIT_CLASS_TEST(TestWithClassificator, RenderOnlyMapDoesNotEnterVillageSearch)
{
  using namespace generator::tests_support;
  using feature::DataHeader;

  auto overlay = platform::LocalCountryFile::MakeForTesting("Mukshat_RenderOnly_Locality");
  auto indexed = platform::LocalCountryFile::MakeForTesting("Mukshat_Indexed_Locality");
  SCOPE_GUARD(cleanup, [&]
  {
    platform::CountryIndexes::DeleteFromDisk(overlay);
    platform::CountryIndexes::DeleteFromDisk(indexed);
    overlay.DeleteFromDisk(MapFileType::Map);
    indexed.DeleteFromDisk(MapFileType::Map);
  });

  auto const point = mercator::FromLatLon(24.7136, 46.6753);
  {
    TestMwmBuilder builder(overlay, DataHeader::MapType::Country);
    builder.Add(TestVillage(point, "Drawn overlay village", "en", 1));
    builder.Add(TestVillage(mercator::FromLatLon(24.60, 46.50), "Overlay south", "en", 1));
    builder.Add(TestVillage(mercator::FromLatLon(24.80, 46.80), "Overlay north", "en", 1));
    builder.Finish();
    FilesContainerW container(overlay.GetPath(MapFileType::Map), FileWriter::OP_WRITE_EXISTING);
    container.DeleteSection(SEARCH_INDEX_FILE_TAG);
    container.Finish();
  }
  {
    TestMwmBuilder builder(indexed, DataHeader::MapType::Country);
    builder.Add(TestVillage(point, "Indexed village", "en", 1));
    builder.Add(TestVillage(mercator::FromLatLon(24.60, 46.50), "Indexed south", "en", 1));
    builder.Add(TestVillage(mercator::FromLatLon(24.80, 46.80), "Indexed north", "en", 1));
    builder.Finish();
  }

  FrozenDataSource dataSource;
  auto const overlayId = dataSource.Register(overlay);
  auto const indexedId = dataSource.Register(indexed);
  TEST_EQUAL(overlayId.second, MwmSet::RegResult::Success, ());
  TEST_EQUAL(indexedId.second, MwmSet::RegResult::Success, ());
  {
    auto handle = dataSource.GetMwmHandleById(overlayId.first);
    TEST(handle.IsAlive(), ());
    TEST(handle.GetValue()->HasGeometryIndex(), ());
    TEST(!handle.GetValue()->HasSearchIndex(), ());
  }

  base::Cancellable cancellable;
  search::VillagesCache villages(cancellable);
  search::CitiesBoundariesTable boundaries(dataSource);
  search::LocalityFinder finder(dataSource, boundaries, villages);
  for (int i = 0; i < 3; ++i)
  {
    finder.ClearCache();
    auto const * locality = finder.GetBestLocality(point);
    TEST(locality != nullptr, ());
    std::string_view name;
    locality->GetSpecifiedOrDefaultName(StringUtf8Multilang::kEnglishCode, name);
    TEST_EQUAL(name, "Indexed village", ());
    TEST(overlayId.first.IsAlive(), ("Render-only map must remain registered"));
  }
}
}  // namespace render_only_locality_test
