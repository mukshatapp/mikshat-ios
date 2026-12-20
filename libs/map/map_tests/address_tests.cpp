#include "testing/testing.hpp"

#include "search/reverse_geocoder.hpp"

#include "indexer/classificator_loader.hpp"
#include "indexer/data_source.hpp"
#include "indexer/feature_algo.hpp"
#include "indexer/feature_utils.hpp"
#include "indexer/ftypes_matcher.hpp"
#include "indexer/mwm_set.hpp"
#include "indexer/scales.hpp"
#include "indexer/search_string_utils.hpp"

#include "platform/preferred_languages.hpp"

#include "coding/string_utf8_multilang.hpp"

#include "base/logging.hpp"

#include <memory>
#include <string>

namespace address_tests
{
using namespace search;
using namespace platform;

void TestAddress(ReverseGeocoder & coder, ms::LatLon const & ll, std::string_view localizedStreet,
                 std::string_view defaultStreet, std::string const & houseNumber,
                 DataSource const * diagnosticSource = nullptr)
{
  ReverseGeocoder::Address addr;
  auto const point = mercator::FromLatLon(ll);
  coder.GetNearbyAddress(point, addr);

  if (diagnosticSource && (addr.GetStreetName() != defaultStreet || addr.GetHouseNumber() != houseNumber))
  {
    // Diagnose the captured result without repeating the address query used by the assertions.
    size_t candidate = 0;
    diagnosticSource->ForClosestToPoint([&](FeatureType & ft)
    {
      auto const & number = ft.GetHouseNumber().empty() && ftypes::IsAddressInterpolChecker::Instance()(ft)
                              ? ft.GetRef()
                              : ft.GetHouseNumber();
      if (number.empty())
        return;
      double const distance = feature::GetMinDistanceMeters(ft, point);
      if (distance > ReverseGeocoder::kLookupRadiusM)
        return;
      ++candidate;
      if (candidate > 20 && distance != 0 && number != houseNumber)
        return;
      ReverseGeocoder::Address exact;
      bool const matched = coder.GetExactAddress(ft, exact);
      LOG(LINFO, ("ReverseGeocoder fixture candidate", candidate, ft.GetID(), number, distance, matched, exact));
    }, [] { return false; }, point, ReverseGeocoder::kLookupRadiusM, scales::GetUpperScale());
  }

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
                 StringUtf8Multilang const & streetNames, std::string const & houseNumber,
                 DataSource const * diagnosticSource = nullptr)
{
  feature::NameParamsOut out;
  feature::GetReadableName(
      {streetNames, mwmInfo->GetRegionData(), languages::GetCurrentMapLanguage(), false /* allowTranslit */}, out);

  TestAddress(coder, ll, out.primary, streetNames.GetDefaultString(), houseNumber, diagnosticSource);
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
    TestAddress(coder, mwmInfo, {53.89815, 27.54265}, streetNames, "32");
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
    TestAddress(coder, mwmInfo, {53.89666, 27.54904}, streetNames, "19", &dataSource);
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
}  // namespace address_tests
