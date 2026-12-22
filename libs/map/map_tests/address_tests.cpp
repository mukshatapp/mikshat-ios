#include "testing/testing.hpp"

#include "generator/generator_tests_support/test_feature.hpp"
#include "generator/generator_tests_support/test_mwm_builder.hpp"

#include "search/reverse_geocoder.hpp"

#include "indexer/classificator_loader.hpp"
#include "indexer/data_source.hpp"
#include "indexer/feature_algo.hpp"
#include "indexer/feature_utils.hpp"
#include "indexer/mwm_set.hpp"
#include "indexer/scales.hpp"
#include "indexer/search_string_utils.hpp"

#include "platform/local_country_file.hpp"
#include "platform/platform.hpp"
#include "platform/platform_tests_support/writable_dir_changer.hpp"
#include "platform/preferred_languages.hpp"

#include "coding/string_utf8_multilang.hpp"

#include <memory>
#include <string>

namespace address_tests
{
using namespace search;
using namespace platform;

void TestAddress(ReverseGeocoder & coder, ms::LatLon const & ll, std::string_view localizedStreet,
                 std::string_view defaultStreet, std::string const & houseNumber)
{
  ReverseGeocoder::Address addr;
  coder.GetNearbyAddress(mercator::FromLatLon(ll), addr);

  TEST_EQUAL(addr.GetStreetName(), defaultStreet, (addr));
  TEST_EQUAL(addr.m_street.m_name, localizedStreet, (addr));
  TEST_EQUAL(houseNumber, addr.GetHouseNumber(), (addr));

  bool constexpr ignoreSynonyms = false;
  TEST_EQUAL(GetStreetNameAsKey(addr.m_street.m_name, ignoreSynonyms),
             GetStreetNameAsKey(localizedStreet, ignoreSynonyms), (addr));
  TEST_EQUAL(GetStreetNameAsKey(addr.GetStreetName(), ignoreSynonyms),
             GetStreetNameAsKey(defaultStreet, ignoreSynonyms), (addr));
}

void TestAddress(ReverseGeocoder & coder, std::shared_ptr<MwmInfo> mwmInfo, ms::LatLon const & ll,
                 StringUtf8Multilang const & streetNames, std::string const & houseNumber)
{
  feature::NameParamsOut out;
  feature::GetReadableName(
      {streetNames, mwmInfo->GetRegionData(), languages::GetCurrentMapLanguage(), false /* allowTranslit */}, out);

  TestAddress(coder, ll, out.primary, streetNames.GetDefaultString(), houseNumber);
}

UNIT_TEST(ReverseGeocoder_Smoke)
{
  classificator::Load();

  LocalCountryFile file = LocalCountryFile::MakeForTesting("minsk-pass");

  FrozenDataSource dataSource;
  auto const regResult = dataSource.RegisterMap(file);
  TEST_EQUAL(regResult.second, MwmSet::RegResult::Success, ());

  auto mwmInfo = regResult.first.GetInfo();

  TEST(mwmInfo != nullptr, ());

  ReverseGeocoder coder(dataSource);

  // All streets in minsk-pass have Belarusian name=, hence default == be below.
  {
    StringUtf8Multilang streetNames;
    streetNames.AddString("default", "вуліца Мяснікова");
    streetNames.AddString("int_name", "vulica Miasnikova");
    streetNames.AddString("be", "вуліца Мяснікова");
    streetNames.AddString("ru", "улица Мясникова");
    // Address node 2949617264 in minsk-pass.osm; the old point is closer to building 34А.
    TestAddress(coder, mwmInfo, {53.8980891, 27.5424319}, streetNames, "32");
  }
  {
    StringUtf8Multilang streetNames;
    streetNames.AddString("default", "вуліца Няміга");
    streetNames.AddString("int_name", "vulica Niamiha");
    streetNames.AddString("be", "вуліца Няміга");
    streetNames.AddString("ru", "улица Немига");
    TestAddress(coder, mwmInfo, {53.8997617, 27.5429365}, streetNames, "40");
  }
  {
    StringUtf8Multilang streetNames;
    streetNames.AddString("default", "Савецкая вуліца");
    streetNames.AddString("int_name", "Savieckaja vulica");
    streetNames.AddString("be", "Савецкая вуліца");
    streetNames.AddString("ru", "Советская улица");
    TestAddress(coder, mwmInfo, {53.89666, 27.54904}, streetNames, "19");
  }
  {
    StringUtf8Multilang streetNames;
    streetNames.AddString("default", "праспект Незалежнасці");
    streetNames.AddString("int_name", "praspiekt Niezaliežnasci");
    streetNames.AddString("be", "праспект Незалежнасці");
    streetNames.AddString("ru", "проспект Независимости");
    TestAddress(coder, mwmInfo, {53.89724, 27.54983}, streetNames, "11");
  }
  {
    StringUtf8Multilang streetNames;
    streetNames.AddString("int_name", "vulica Karla Marksa");
    streetNames.AddString("default", "вуліца Карла Маркса");
    streetNames.AddString("be", "вуліца Карла Маркса");
    streetNames.AddString("ru", "улица Карла Маркса");
    TestAddress(coder, mwmInfo, {53.89745, 27.55835}, streetNames, "18А");
  }
}

UNIT_TEST(ReverseGeocoder_ContainingHouseAfterManyFartherCandidates)
{
  using namespace generator::tests_support;
  classificator::Load();
  WritableDirChanger const writableDir("reverse_geocoder_dense_addresses");
  auto const point = mercator::FromLatLon(24.8, 46.7);

  // Country maps are visited by name. The first map contributes twelve farther addresses before
  // the second map contributes the building containing the query point.
  LocalCountryFile farCountry(GetPlatform().WritableDir(), CountryFile("A_FarAddresses"), 0 /* version */);
  LocalCountryFile nearCountry(GetPlatform().WritableDir(), CountryFile("Z_ContainingHouse"), 0 /* version */);
  {
    TestMwmBuilder builder(farCountry, feature::DataHeader::MapType::Country);
    builder.Add(
        TestStreet({{point.x + 0.001, point.y - 0.001}, {point.x + 0.001, point.y + 0.001}}, "Far Street", "en"));
    for (size_t i = 0; i < 12; ++i)
      builder.Add(TestBuilding(m2::PointD(point.x + 0.001, point.y + 0.00001 * i), "", std::to_string(100 + i),
                               "Far Street", "en"));
  }
  {
    TestMwmBuilder builder(nearCountry, feature::DataHeader::MapType::Country);
    builder.Add(TestStreet({{point.x - 0.001, point.y}, {point.x + 0.001, point.y}}, "Containing Street", "en"));
    builder.Add(TestBuilding(mercator::RectByCenterXYAndSizeInMeters(point, 20), "", "19", "Containing Street", "en"));
  }

  FrozenDataSource dataSource;
  TEST_EQUAL(dataSource.RegisterMap(farCountry).second, MwmSet::RegResult::Success, ());
  TEST_EQUAL(dataSource.RegisterMap(nearCountry).second, MwmSet::RegResult::Success, ());
  ReverseGeocoder coder(dataSource);
  ReverseGeocoder::Address addr;
  coder.GetNearbyAddress(point, addr);

  size_t candidates = 0;
  size_t containingHousePosition = 0;
  dataSource.ForClosestToPoint([&](FeatureType & ft)
  {
    if (ft.GetHouseNumber().empty())
      return;
    double const distance = feature::GetMinDistanceMeters(ft, point);
    if (distance > ReverseGeocoder::kLookupRadiusM)
      return;
    ++candidates;
    if (ft.GetHouseNumber() == "19")
    {
      containingHousePosition = candidates;
      TEST_EQUAL(distance, 0.0, ());
    }
    else
      TEST_GREATER(distance, 0.0, ());
  }, [] { return false; }, point, ReverseGeocoder::kLookupRadiusM, scales::GetUpperScale());
  TEST_EQUAL(candidates, 13, ());
  TEST_EQUAL(containingHousePosition, 13, ("The old ten-candidate traversal limit must miss this house"));
  TEST_EQUAL(addr.GetHouseNumber(), "19", (addr));
  TEST_EQUAL(addr.GetStreetName(), "Containing Street", (addr));
  TEST_EQUAL(addr.GetDistance(), 0.0, (addr));

  ReverseGeocoder::Address tightAddress;
  coder.GetNearbyAddress(point, 0.5 /* maxDistanceM */, tightAddress);
  TEST_EQUAL(tightAddress.GetHouseNumber(), "19", (tightAddress));
  ReverseGeocoder::Address noAddress;
  coder.GetNearbyAddress({point.x + 0.0005, point.y}, 0.5 /* maxDistanceM */, noAddress);
  TEST(!noAddress.IsValid(), ("A small lookup radius must not include farther address geometry", noAddress));
}
}  // namespace address_tests
