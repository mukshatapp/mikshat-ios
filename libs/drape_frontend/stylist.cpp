#include "drape_frontend/stylist.hpp"
#include "indexer/mikshat_map_visibility.hpp"

#include "indexer/classificator.hpp"
#include "indexer/classificator_loader.hpp"
#include "indexer/feature.hpp"
#include "indexer/feature_utils.hpp"
#include "indexer/feature_visibility.hpp"
#include "indexer/scales.hpp"

#include "drape/hatching_decl.hpp"

#include <algorithm>
#include <bitset>
#include <limits>

namespace df
{
IsProtectedAreaChecker::IsProtectedAreaChecker()
  : ftypes::BaseCheckerEx(
        {{"boundary", "national_park"}, {"boundary", "protected_area"}, {"leisure", "nature_reserve"}})
{}

IsHatchingTerritoryChecker::TwoLevel45::TwoLevel45()
  : ftypes::BaseCheckerEx({{"amenity", "prison"},
                           {"boundary", "aboriginal_lands"},
                           {"boundary", "national_park"},
                           {"boundary", "protected_area"},
                           {"landuse", "military"},
                           {"leisure", "nature_reserve"}})
{}

IsHatchingTerritoryChecker::IsHatchingTerritoryChecker()
{
  Classificator const & c = classif();
  m_2levelDash = c.GetTypeByPath({"natural", "wetland"});
}

std::string_view IsHatchingTerritoryChecker::GetHatch(uint32_t type) const
{
  // Matching with subtypes (see Stylist_IsHatching test).

  if (m_2level45(type))
    return dp::k45dHatching;

  if (m_2levelDash == ftype::Trunc(type, 2))
    return dp::kDashHatching;

  return {};
}

std::string_view IsHatchingTerritoryChecker::GetHatch(feature::TypesHolder const & types) const
{
  for (uint32_t t : types)
  {
    auto s = GetHatch(t);
    if (!s.empty())
      return s;
  }
  return {};
}

IsAreaPatternChecker::Stipple::Stipple()
  : ftypes::BaseCheckerEx({{"natural", "beach"},  // natural=sand is a beach subtype
                           {"natural", "desert"}})
{}

IsAreaPatternChecker::IntermittentWater::IntermittentWater()
  : ftypes::BaseCheckerEx({{"natural", "water", "intermittent"}, {"landuse", "basin", "intermittent"}})
{}

IsAreaPatternChecker::Speckle::Speckle() : ftypes::BaseCheckerEx({{"natural", "scree"}, {"natural", "bare_rock"}}) {}

IsAreaPatternChecker::Grid::Grid() : ftypes::BaseCheckerEx({{"landuse", "orchard"}, {"landuse", "vineyard"}}) {}

std::string_view IsAreaPatternChecker::GetPattern(uint32_t type) const
{
  if (m_stipple(type) || IsIntermittentWater(type))
    return dp::kStipplePattern;
  if (m_speckle(type))
    return dp::kSpecklePattern;
  if (m_grid(type))
    return dp::kGridPattern;
  return {};
}

std::string_view IsAreaPatternChecker::GetPattern(feature::TypesHolder const & types) const
{
  for (uint32_t t : types)
  {
    auto s = GetPattern(t);
    if (!s.empty())
      return s;
  }
  return {};
}

void CaptionDescription::Init(FeatureType & f, int8_t deviceLang, int zoomLevel, feature::GeomType geomType,
                              bool auxCaptionExists)
{
  if (auto const & info = f.GetID().m_mwmId.GetInfo())
    m_mwmRegionLang = feature::GetRegionLang(info->GetRegionData());

  // An unqualified OSM `name=` is reported as kDefaultCode, which is not a real BCP-47 tag.
  // Resolve it to the region's on-the-ground language so HarfBuzz applies the matching OpenType
  // `locl` glyph variants (Turkish dotless-i, Serbian Cyrillic, CJK regional forms). Multi-lingual
  // regions may guess wrong, but a shared-script mismatch is mostly harmless and strictly better
  // than passing no hint at all.
  auto const localizeLang = [this](int8_t lang)
  { return lang == StringUtf8Multilang::kDefaultCode ? m_mwmRegionLang : lang; };

  feature::NameParamsOut out;
  // TODO(pastk) : remove forced secondary text for all lines and set it via styles for major roads and rivers only.
  // ATM even minor paths/streams/etc use secondary which makes their pathtexts take much more space.
  if (zoomLevel > scales::GetUpperWorldScale() && (auxCaptionExists || geomType == feature::GeomType::Line))
  {
    // Get both primary and secondary/aux names.
    f.GetPreferredNames(true /* allowTranslit */, deviceLang, out);
    m_auxText = out.secondary;
    m_auxTextLang = localizeLang(out.secondaryLang);
  }
  else
  {
    // Returns primary name only.
    f.GetReadableName(true /* allowTranslit */, deviceLang, out);
  }
  m_mainText = out.GetPrimary();
  m_mainTextLang = localizeLang(out.primaryLang);
  ASSERT(m_auxText.empty() || !m_mainText.empty(), ("auxText without mainText"));

  uint8_t constexpr kLongCaptionsMaxZoom = 4;
  size_t constexpr kLowWorldMaxTextSize = 50;
  if (zoomLevel <= kLongCaptionsMaxZoom && m_mainText.size() > kLowWorldMaxTextSize)
  {
    m_mainText.clear();
    m_auxText.clear();
    m_mainTextLang = m_auxTextLang = StringUtf8Multilang::kUnsupportedLanguageCode;
    return;
  }

  // Set max text size to avoid VB/IB overflow in rendering.
  size_t constexpr kMaxTextSize = 200;
  if (m_mainText.size() > kMaxTextSize)
    m_mainText = m_mainText.substr(0, kMaxTextSize) + "...";

  // TODO(pastk) : its better to determine housenumbers minZoom once upon drules load and cache it,
  // but it'd mean a lot of housenumbers-specific logic in otherwise generic RulesHolder..
  uint8_t constexpr kHousenumbersMinZoom = 16;
  if (geomType != feature::GeomType::Line && zoomLevel >= kHousenumbersMinZoom &&
      (auxCaptionExists || m_mainText.empty()))
  {
    // TODO(pastk) : its not obvious that a housenumber display is dependent on a secondary caption drule existance in
    // styles.
    m_houseNumberText = f.GetHouseNumber();
    if (!m_houseNumberText.empty() && !m_mainText.empty() && m_houseNumberText.find(m_mainText) != std::string::npos)
    {
      m_mainText.clear();
      m_mainTextLang = StringUtf8Multilang::kUnsupportedLanguageCode;
    }
  }
}

void Stylist::ProcessKey(FeatureType & f, drule::Key const & key, drule::RulesHolder const & rules,
                         bool isProtectedArea)
{
  drule::BaseRule const * const dRule = rules.Find(key);
#ifdef DEBUG
  using feature::GeomType;
  auto const geomType = f.GetGeomType();
#endif  // DEBUG
  switch (key.m_type)
  {
  case drule::symbol:
    ASSERT(dRule->GetSymbol() && !m_symbolRule && (geomType == GeomType::Point || geomType == GeomType::Area),
           (m_symbolRule == nullptr, geomType, f.DebugString()));
    m_symbolRule = dRule->GetSymbol();
    break;
  case drule::caption:
    ASSERT(dRule->GetCaption() && dRule->GetCaption()->primary.has_value() && !m_captionRule &&
               (geomType == GeomType::Point || geomType == GeomType::Area),
           (m_captionRule == nullptr, f.DebugString()));
    m_captionRule = dRule->GetCaption();
    break;
  case drule::pathtext:
    ASSERT(dRule->GetPathtext() && dRule->GetPathtext()->primary.has_value() && !m_pathtextRule &&
               geomType == GeomType::Line,
           (m_pathtextRule == nullptr, geomType, f.DebugString()));
    m_pathtextRule = dRule->GetPathtext();
    break;
  case drule::shield:
    ASSERT(dRule->GetShield() && !m_shieldRule && geomType == GeomType::Line,
           (m_shieldRule == nullptr, geomType, f.DebugString()));
    m_shieldRule = dRule->GetShield();
    break;
  case drule::line:
    ASSERT(dRule->GetLine() && geomType == GeomType::Line, (geomType, f.DebugString()));
    m_lineRules.push_back(dRule->GetLine());
    break;
  case drule::area:
    ASSERT(dRule->GetArea() && geomType == GeomType::Area, (geomType, f.DebugString()));
    if (key.m_hatching)
    {
      ASSERT(!m_hatchingRule, (f.DebugString()));
      m_hatchingRule = dRule->GetArea();
      m_isProtectedAreaHatching = isProtectedArea;
    }
    else
    {
      ASSERT(!m_areaRule, (f.DebugString()));
      m_areaRule = dRule->GetArea();
      m_isProtectedAreaFill = isProtectedArea;
    }
    break;
  // TODO(pastk) : check if circle/waymarker support exists still (not used in styles ATM).
  case drule::circle:
  case drule::waymarker:
  default: ASSERT(false, (key.m_type, f.DebugString())); return;
  }
}

Stylist::Stylist(FeatureType & f, uint8_t zoomLevel, int8_t deviceLang, MapStyle style, uint8_t outdoorVisibility)
{
  ASSERT(classificator::IsStyleLoaded(style), ("Drawing rules for the style are not loaded", style));
  auto const & rules = drule::GetRules(style);

  feature::TypesHolder const types(f);
  Classificator const & cl = classif(style);
  auto const & info = f.GetID().m_mwmId.GetInfo();
  bool const allDetails = feature::HasMikshatDetailVisibility(outdoorVisibility) && info &&
                          info->GetType() == MwmInfo::COUNTRY;
  auto const getSuitable = [&](uint32_t type, feature::GeomType geometry, drule::KeysT & result)
  {
    auto const * object = cl.GetObject(type);
    object->GetSuitable(zoomLevel, geometry, result);
    if (!allDetails)
      return;

    // Check runtime branches at each scale before deciding that a rule kind
    // exists: an unpaved-road rule must not suppress a later paved-road one.
    // Retain the actual current stroke/size whenever one is already present.
    if (object->IsDrawableAny())
      feature::PrepareMikshatOverviewGeometry(f, zoomLevel, true);
    feature::FilterRulesByRuntimeSelector(f, zoomLevel, rules, result);
    std::bitset<drule::count_of_rules> present;
    for (auto const & key : result)
      present.set(key.m_type);
    std::bitset<drule::count_of_rules> wanted;
    for (auto const & key : object->GetDrawRules())
      if (key.m_scale > zoomLevel &&
          (geometry == feature::GeomType::Line ?
               (key.m_type == drule::line || key.m_type == drule::pathtext || key.m_type == drule::shield) :
               (key.m_type == drule::caption || key.m_type == drule::symbol ||
                (geometry == feature::GeomType::Area && key.m_type == drule::area))))
        wanted.set(key.m_type);
    int const lastScale = object->GetDrawScaleRange().second;
    for (int scale = zoomLevel + 1; scale <= lastScale && (present & wanted) != wanted; ++scale)
    {
      drule::KeysT future;
      object->GetSuitable(scale, geometry, future);
      feature::FilterRulesByRuntimeSelector(f, zoomLevel, rules, future);
      auto found = present;
      for (auto const & key : future)
      {
        if (!present.test(key.m_type))
        {
          result.push_back(key);
          found.set(key.m_type);
        }
      }
      present = found;
    }
  };

  uint32_t mainOverlayType = 0;
  if (types.Size() == 1)
    mainOverlayType = types.front();
  else
  {
    // Determine main overlays type by priority. Priorities might be different across zoom levels
    // so a max value across all zooms is used to make sure main type doesn't change.
    int overlaysMaxPriority = std::numeric_limits<int>::min();
    for (uint32_t t : types)
    {
      auto const outdoorCategory = feature::GetMikshatOutdoorTypeVisibility(t, f);
      if (outdoorCategory != 0 && (outdoorVisibility & outdoorCategory) == 0)
        continue;
      int const priority = cl.GetObject(t)->GetMaxOverlaysPriority();
      if (priority > overlaysMaxPriority)
      {
        overlaysMaxPriority = priority;
        mainOverlayType = t;
      }
    }
  }

  auto const & hatchingChecker = IsHatchingTerritoryChecker::Instance();
  auto const & areaPatternChecker = IsAreaPatternChecker::Instance();
  auto const & protectedAreaChecker = IsProtectedAreaChecker::Instance();
  // BG-top style groups give intermittent water drawing priority 20, permanent water 40, and
  // ditch/drain/wastewater 50. A 25-point selection boost places intermittent water between the latter
  // two without changing its drawing depth.
  int constexpr kIntermittentWaterSelectionBoost = 25;
  auto const geomType = types.GetGeomType();

  drule::KeysT keys;
  drule::KeysT areaOutlineKeys;
  struct AreaRuleSource
  {
    size_t m_index;
    bool m_isProtected;
    std::string_view m_hatch;
  };
  buffer_vector<AreaRuleSource, 4> areaRuleSources;
  for (uint32_t t : types)
  {
    auto const outdoorCategory = feature::GetMikshatOutdoorTypeVisibility(t, f);
    bool const outsideOutdoorScale = outdoorCategory != 0 && (outdoorVisibility & outdoorCategory) == 0;
    if (outsideOutdoorScale && outdoorCategory != feature::kMikshatSandyVisibility)
      continue;
    if (geomType == feature::GeomType::Area && protectedAreaChecker(t))
    {
      drule::KeysT lineKeys;
      getSuitable(t, feature::GeomType::Line, lineKeys);
      for (auto const & key : lineKeys)
        if (key.m_type == drule::line)
          areaOutlineKeys.push_back(key);
    }
    drule::KeysT typeKeys;
    getSuitable(t, geomType, typeKeys);
    auto const hatch = hatchingChecker.GetHatch(t);

    for (auto & k : typeKeys)
    {
      // Sandy landcover remains visible; only its names have the 15 km threshold.
      if (outsideOutdoorScale && (k.m_type == drule::caption || k.m_type == drule::pathtext))
        continue;
      // The intermittent fill wins on the same feature, while separate permanent-water polygons draw above it.
      if (types.Size() > 1 && k.m_type == drule::area && areaPatternChecker.IsIntermittentWater(t))
        k.m_priority += kIntermittentWaterSelectionBoost;

      // Take overlay drules from the main type only.
      if (t == mainOverlayType || (k.m_type != drule::caption && k.m_type != drule::symbol &&
                                   k.m_type != drule::shield && k.m_type != drule::pathtext))
      {
        if (k.m_type == drule::area)
        {
          k.m_hatching = !hatch.empty();
          areaRuleSources.push_back({k.m_index, protectedAreaChecker(t), hatch});
        }
        keys.push_back(k);
      }
    }
  }

  feature::FilterRulesByRuntimeSelector(f, zoomLevel, rules, keys);
  feature::FilterRulesByRuntimeSelector(f, zoomLevel, rules, areaOutlineKeys);

  if (!areaOutlineKeys.empty())
  {
    // Multiple protection tags still describe one boundary, not stacked copies.
    auto const best =
        std::max_element(areaOutlineKeys.begin(), areaOutlineKeys.end(),
                         [](auto const & left, auto const & right) { return left.m_priority < right.m_priority; });
    m_areaOutlineRules.push_back(rules.Find(*best)->GetLine());
  }

  if (keys.empty() && m_areaOutlineRules.empty())
    return;

  // Leave only one area drule and an optional hatching drule.
  drule::MakeUnique(keys);

  for (auto const & key : keys)
  {
    // Preserve the source of each selected fill: the same feature can also contain water, forest or wetland rules.
    auto const source = std::find_if(areaRuleSources.begin(), areaRuleSources.end(), [&key](auto const & s)
    { return s.m_index == key.m_index && (!s.m_hatch.empty()) == key.m_hatching; });
    ProcessKey(f, key, rules, source != areaRuleSources.end() && source->m_isProtected);
    if (key.m_type == drule::area && key.m_hatching)
    {
      ASSERT(source != areaRuleSources.end(), ());
      m_hatchingPattern = source->m_hatch;
    }
  }

  if (m_captionRule || m_pathtextRule)
  {
    bool const auxExists = (m_captionRule && m_captionRule->secondary.has_value()) ||
                           (m_pathtextRule && m_pathtextRule->secondary.has_value());
    // Housenumbers are details too. Their text and address rule follow the same
    // ruler eligibility, while ordinary label collision priorities still apply.
    m_captionDescriptor.Init(f, deviceLang, allDetails ? std::max<int>(zoomLevel, 16) : zoomLevel, geomType, auxExists);

    if (m_captionDescriptor.IsHouseNumberExists())
    {
      bool isGood = true;
      if (!allDetails && zoomLevel < scales::GetPointHousenumbersScale())
      {
        if (geomType == feature::GeomType::Area)
        {
          // Don't display housenumbers when an area (e.g. a building) is too small.
          m2::RectD const r = f.GetLimitRect(zoomLevel);
          isGood = std::min(r.SizeX(), r.SizeY()) > scales::GetEpsilonForHousenumbers(zoomLevel);
        }
        else
          isGood = false;
      }

      if (isGood)
      {
        // Use building-address' caption drule to display house numbers.
        static auto const addressType = cl.GetTypeByPath({"building", "address"});
        if (mainOverlayType == addressType)
        {
          // Optimization: just duplicate the drule if the main type is building-address.
          ASSERT(m_captionRule, ());
          m_houseNumberRule = m_captionRule;
        }
        else
        {
          drule::KeysT addressKeys;
          getSuitable(addressType, geomType, addressKeys);
          if (!addressKeys.empty())
          {
            // A caption drule exists for this zoom level.
            ASSERT(addressKeys.size() == 1 && addressKeys[0].m_type == drule::caption,
                   ("building-address should contain a caption drule only"));
            ASSERT(m_houseNumberRule == nullptr, ());
            m_houseNumberRule = rules.Find(addressKeys[0])->GetCaption();
          }
        }
      }
    }

    if (!m_captionDescriptor.IsNameExists())
    {
      m_captionRule = nullptr;
      m_pathtextRule = nullptr;
    }
  }

  if (m_shieldRule)
  {
    m_roadShields = ftypes::GetRoadShields(f);
    if (m_roadShields.empty())
      m_shieldRule = nullptr;
  }
}

}  // namespace df
