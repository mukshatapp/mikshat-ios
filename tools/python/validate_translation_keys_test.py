#!/usr/bin/env python3
"""Unit tests for every supported localized-string reference form."""

import io
import os
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

import validate_translation_keys as v


class CoreMatcherTest(unittest.TestCase):
    def test_get_localized_string(self):
        self.assertEqual(v._core_source_matcher('GetLocalizedString("foo")'), {"foo":0})

    def test_two_calls_one_line(self):
        line = '{GetLocalizedString("ft"), GetLocalizedString("miles_per_hour")}'
        self.assertEqual(v._core_source_matcher(line), {"ft":0, "miles_per_hour":0})

    def test_multiline_call(self):
        self.assertEqual(
            v._core_source_matcher('GetLocalizedString(\n    "baz")'), {"baz": 1}
        )

    def test_category_literals_have_their_own_lines(self):
        source = (
            'DisplayedCategories::DisplayedCategories() {\n'
            '  m_keys = {"category_eat",\n'
            '            "category_hotel"};\n'
            '}\n'
        )
        self.assertEqual(
            v._category_source_matcher(source),
            {"category_eat": 1, "category_hotel": 2},
        )

    def test_strings_bundle_ternary_lines(self):
        source = 'bundle.GetString(condition ?\n    "core_entrance" :\n    "core_exit")'
        self.assertEqual(
            v._core_source_matcher(source), {"core_entrance": 1, "core_exit": 2}
        )

    def test_strings_bundle_literal(self):
        self.assertEqual(
            v._core_source_matcher('bundle.GetString("core_my_places")'),
            {"core_my_places":0},
        )

    def test_strings_bundle_ternary(self):
        line = 'bundle.GetString(isEntrance ? "core_entrance" : "core_exit")'
        self.assertEqual(v._core_source_matcher(line), {"core_entrance":0, "core_exit":0})

    def test_category_literals(self):
        line = (
            'DisplayedCategories::DisplayedCategories() {'
            'm_keys = {"category_eat", "category_hotel"};}'
        )
        self.assertEqual(
            v._core_source_matcher(line), {"category_eat":0, "category_hotel":0}
        )

    def test_category_matcher(self):
        line = (
            'DisplayedCategories::DisplayedCategories() {'
            'm_keys = {"category_eat", "category_hotel"};}'
        )
        self.assertEqual(
            v._category_source_matcher(line), {"category_eat":0, "category_hotel":0}
        )

    def test_unrelated_keys_member_is_ignored(self):
        line = 'Widget::Widget() {m_keys = {"not_a_translation", "also_not"};}'
        self.assertEqual(v._category_source_matcher(line), {})

    def test_unrelated_category_literal_is_ignored(self):
        self.assertEqual(v._core_source_matcher('Check("category_old")'), {})

    def test_dynamic_key_not_captured(self):
        self.assertEqual(v._core_source_matcher("GetLocalizedString(reasonKey)"), {})


class QtMatcherTest(unittest.TestCase):
    def test_literal_calls(self):
        cases = [
            ('Tr("app_exit")', {"app_exit": 0}),
            ('qt::Tr("version").arg("not_a_key")', {"version": 0}),
            ('::qt::Tr("version")', {"version": 0}),
            ('qt::Tr("count", n)', {"count": 0}),
            ('QT_TRID_NOOP("stored")', {"stored": 0}),
            ('QT_TRID_N_NOOP("plural")', {"plural": 0}),
            ('qt::Tr (\n  "count",\n  n)', {"count": 1}),
            ('Tr("first");\nqt::Tr("second")', {"first": 0, "second": 1}),
        ]
        for scanners in (v._SCANNERS, v._STRICT_SCANNERS):
            for source, expected in cases:
                with self.subTest(source=source, strict=scanners is v._STRICT_SCANNERS):
                    references = {}
                    for _, matcher in scanners["qt"]:
                        references.update(matcher(source))
                    self.assertEqual(references, expected)

    def test_nonliteral_and_unrelated_calls_are_ignored(self):
        for source in ('Tr(key)', 'qt::Tr(key)', 'tr("Source text")', 'SomeTr("not_a_key")'):
            for scanners in (v._SCANNERS, v._STRICT_SCANNERS):
                with self.subTest(source=source, strict=scanners is v._STRICT_SCANNERS):
                    for _, matcher in scanners["qt"]:
                        self.assertEqual(matcher(source), {})

    def test_qt_calls_are_not_core_references(self):
        self.assertEqual(v._core_source_matcher('Tr("first"); qt::Tr("second")'), {})


class QtValidationTest(unittest.TestCase):
    @staticmethod
    def _validate(definitions, sources):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("data/strings", "libs", "qt", "android", "iphone/Maps", "iphone/CoreApi"):
                (root / name).mkdir(parents=True, exist_ok=True)
            strings = "[[Strings]]\n\n" + "\n".join(
                f"[{key}]\ntags = {tags}\nen = Message\n" for key, tags in definitions.items()
            )
            (root / "data/strings/strings.txt").write_text(strings, encoding="utf-8")
            for name, source in sources.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(source, encoding="utf-8")
            output = io.StringIO()
            with patch.object(v, "_REPO_ROOT", root), redirect_stdout(output):
                result = v.main()
        return result, output.getvalue()

    def test_qt_only_reference_needs_no_mobile_tags(self):
        result, output = self._validate({"qt_key": "qt"}, {"qt/widget.cpp": 'qt::Tr("qt_key")'})
        self.assertEqual(result, 0, output)

    def test_qt_reuses_mobile_translation_with_both_tags(self):
        result, output = self._validate(
            {"shared": "qt,android-app"},
            {"qt/widget.cpp": 'Tr("shared")', "android/Main.java": 'getString(R.string.shared)'},
        )
        self.assertEqual(result, 0, output)

    def test_qt_reference_requires_qt_tag(self):
        result, output = self._validate({"shared": ""}, {"qt/widget.cpp": 'Tr("shared")'})
        self.assertEqual(result, 1, output)
        self.assertIn("referenced by Qt but missing its consumer tag", output)
        self.assertIn("- shared (qt)", output)

    def test_shared_core_reference_requires_qt_tag(self):
        result, output = self._validate(
            {"shared": "android-sdk,apple-maps"},
            {"libs/core.cpp": 'platform::GetLocalizedString("shared")'},
        )
        self.assertEqual(result, 1, output)
        self.assertIn("- shared (qt)", output)

    def test_shared_core_reference_justifies_qt_tag(self):
        result, output = self._validate(
            {"shared": "qt,android-sdk,apple-maps"},
            {"libs/core.cpp": 'platform::GetLocalizedString("shared")'},
        )
        self.assertEqual(result, 0, output)

    def test_missing_qt_definition_reports_source_line(self):
        result, output = self._validate(
            {"live": "qt"},
            {"qt/widget.hpp": 'Tr("live");\nqt::Tr(\n  "missing", n);'},
        )
        self.assertEqual(result, 1, output)
        self.assertIn("referenced in code but missing from strings.txt", output)
        self.assertIn("- missing at ", output)
        self.assertIn("qt/widget.hpp:3", output)

    def test_unused_qt_definition_is_rejected(self):
        result, output = self._validate({"unused": "qt"}, {})
        self.assertEqual(result, 1, output)
        self.assertIn("no longer used in the codebase", output)
        self.assertIn("- unused", output)

    def test_qt_reference_does_not_justify_android_tag(self):
        result, output = self._validate(
            {"qt_key": "qt,android-app"}, {"qt/widget.cpp": 'Tr("qt_key")'},
        )
        self.assertEqual(result, 1, output)
        self.assertIn("- qt_key (android)", output)

    def test_qt_reference_does_not_justify_apple_tag(self):
        result, output = self._validate(
            {"qt_key": "qt,apple-maps"}, {"qt/widget.cpp": 'Tr("qt_key")'},
        )
        self.assertEqual(result, 1, output)
        self.assertIn("- qt_key (apple-maps)", output)

    def test_unrelated_tr_call_outside_qt_does_not_keep_key_alive(self):
        result, output = self._validate({"unused": "qt"}, {"libs/other.cpp": 'Tr("unused")'})
        self.assertEqual(result, 1, output)
        self.assertIn("no longer used in the codebase", output)


class IosMatcherTest(unittest.TestCase):
    def test_swift_and_objc_literal(self):
        self.assertEqual(v._ios_source_matcher('L("a")'), {"a":0})
        self.assertEqual(v._ios_source_matcher('L(@"b")'), {"b":0})

    def test_ternary_swift(self):
        line = 'L(category.isVisible ? "hide_from_map" : "zoom_to_country")'
        self.assertEqual(
            v._ios_source_matcher(line), {"hide_from_map": 0, "zoom_to_country": 0}
        )

    def test_ternary_objc(self):
        line = 'L(isApplying ? @"downloader_applying" : @"downloader_process")'
        self.assertEqual(
            v._ios_source_matcher(line), {"downloader_applying": 0, "downloader_process": 0}
        )

    def test_multiline_ternary(self):
        source = 'L(isVisible ?\n  "hide_from_map" :\n  "zoom_to_country")'
        self.assertEqual(
            v._ios_source_matcher(source), {"hide_from_map": 1, "zoom_to_country": 2}
        )

    def test_two_calls_one_line(self):
        line = (
            'CPListItem(text: L("not_all_shown_bookmarks_carplay"), '
            'detailText: L("switch_to_phone_bookmarks_carplay"))'
        )
        self.assertEqual(
            v._ios_source_matcher(line),
            {"not_all_shown_bookmarks_carplay": 0,
             "switch_to_phone_bookmarks_carplay": 0},
        )

    def test_nslocalizedstring_comment_not_captured(self):
        self.assertEqual(
            v._ios_source_matcher('NSLocalizedString(@"real_key", @"comment")'),
            {"real_key": 0},
        )

    def test_url_is_not_an_l_call(self):
        self.assertEqual(v._ios_source_matcher('let u = URL(string: "https")'), {})


class IndirectIosMatcherTest(unittest.TestCase):
    def test_nested_condition_uses_only_the_ternary_values(self):
        source = ('L(check("not_a_key") && bookmark != FrameworkHelper.invalidBookmarkId() ?\n'
                  '  "saved" :\n'
                  '  "failed")')
        self.assertEqual(v._ios_source_matcher(source), {"saved": 1, "failed": 2})

    def test_optional_cast_and_nested_ternary(self):
        source = 'L(error as? RainError == .missing ? "location" : history ? "past" : "forecast")'
        self.assertEqual(v._ios_source_matcher(source), {"location": 0, "past": 0, "forecast": 0})

    def test_optional_invocation_inside_a_condition(self):
        self.assertEqual(v._ios_source_matcher('L(check?() == true ? "yes" : "no")'), {"yes": 0, "no": 0})

    def test_language_argument_is_not_a_key(self):
        self.assertEqual(v._ios_source_matcher('L("tip", languageCode: "ar")'), {"tip": 0})

    def test_concatenated_prefix_is_not_a_complete_key(self):
        self.assertEqual(v._ios_source_matcher('L("prefix_" + value.rawValue)'), {})

    def test_source_comments_do_not_hide_literal_key_values(self):
        source = ('L("used" /* translation note */)\n'
                  'L(check() ? "yes" : "no" /* final branch */)')
        self.assertEqual(v._ios_source_matcher(source), {"used": 0, "yes": 1, "no": 1})

    def test_bundle_default_table_belongs_to_maps(self):
        source = ('english.localizedString(forKey: "finish", value: nil, table: nil)\n'
                  'bundle.localizedString(forKey: "CFBundleDisplayName", value: nil, table: "InfoPlist")')
        self.assertEqual(v._ios_source_matcher(source), {"finish": 0})

    def test_helper_must_be_owned_and_localize_its_key(self):
        source = ('class MikshatAboutViewController {\n'
                  '  configure(label, key: "about", identifier: "not_a_key")\n'
                  '  func configure(_ label: UILabel, key: String) { label.text = L(key) }\n'
                  '}\n'
                  'class Unrelated {\n'
                  '  configure(label, key: "unrelated")\n'
                  '  func configure(_ label: UILabel, key: String) { label.text = L(key) }\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"about": 1})
        self.assertEqual(v._ios_source_matcher(source.replace('label.text = L(key)', 'label.text = key')), {})

    def test_options_and_satellite_messages_keep_their_source_lines(self):
        source = ('class MikshatSaveShareViewController {\n'
                  '  option("share", symbol: "square")\n'
                  '  func option(_ key: String) { button(L(key)) }\n'
                  '}\n'
                  'class MikshatSatelliteController {\n'
                  '  showMessage(key: "unavailable")\n'
                  '  func showMessage(key: String) { alert(L(key)) }\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"share": 1, "unavailable": 5})

    def test_only_qualified_observation_field_owns_a_key(self):
        source = ('MikshatObservationPresentation.field("area", value: "not_a_key")\n'
                  'OtherPresentation.field("unrelated", value: "value")')
        self.assertEqual(v._ios_source_matcher(source), {"area": 0})

    def test_helpers_do_not_treat_concatenated_prefixes_as_complete_keys(self):
        source = ('MikshatObservationPresentation.field("prefix_" + kind, value: value)\n'
                  'class MikshatSatelliteController {\n'
                  '  showMessage(key: "prefix_" + value)\n'
                  '  func showMessage(key: String) { alert(L(key)) }\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {})

    def test_helper_label_must_be_a_top_level_argument(self):
        source = ('class MikshatAboutViewController {\n'
                  '  configure(makeLabel(key: "not_a_key"), key: "about")\n'
                  '  func configure(_ label: UILabel, key: String) { label.text = L(key) }\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"about": 1})

    def test_error_mapping_requires_its_localization_consumer(self):
        source = ('class MikshatOfflineWeatherViewController {\n'
                  '  func showError(_ error: Error) {\n'
                  '    case .missing: key = "missing"\n'
                  '    default: key = "failed"\n'
                  '    alert(message: L(key))\n'
                  '  }\n'
                  '  func unrelated() { key = "not_a_key" }\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"missing": 2, "failed": 3})
        self.assertEqual(v._ios_source_matcher(source.replace('L(key)', 'key')), {})

    def test_literal_list_requires_localization_inside_its_loop(self):
        source = ('class MikshatOfflineMapsViewController {\n'
                  '  for key in ["offline",\n'
                  '              "online"] { label.text = L(key) }\n'
                  '  for key in ["unused"] { print(key) }\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"offline": 1, "online": 2})

    def test_coordinate_row_keys_exclude_placeholders(self):
        source = ('class MikshatCoordinateInputView {\n'
                  '  for (degrees, minutes, direction, placeholders, keys) in [\n'
                  '    (lat, minute, north, ["00", "000"], ["latitude", "minutes"]),\n'
                  '  ] { field.accessibilityLabel = L(keys[index]) }\n'
                  '  let unrelated = (value, ["not_a_key"])\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"latitude": 2, "minutes": 2})
        self.assertEqual(v._ios_source_matcher(source.replace('L(keys[index])', 'keys[index]')), {})

    def test_heading_table_requires_indexed_localization(self):
        source = ('class MikshatToolsViewController {\n'
                  '  let modeKeys = ["sensor", "auto"]\n'
                  '  label.text = L(modeKeys[indexPath.row])\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"sensor": 1, "auto": 1})
        self.assertEqual(v._ios_source_matcher(source.replace('L(modeKeys[indexPath.row])', 'modeKeys[0]')), {})

    def test_cardinal_dictionary_requires_localization_of_its_values(self):
        source = ('class MikshatCompassDial {\n'
                  '  let direction = [0: "north", 90: "east"][degree]\n'
                  '  let text = direction.map { L($0) }\n'
                  '}')
        self.assertEqual(v._ios_source_matcher(source), {"north": 1, "east": 1})
        self.assertEqual(v._ios_source_matcher(source.replace('L($0)', '$0')), {})

    def test_unused_title_metadata_does_not_keep_a_translation_alive(self):
        source = ('struct MikshatSupplementaryMap { let titleKey: String }\n'
                  'let catalog: [MikshatSupplementaryMap] = [.init(titleKey: "unused")]')
        self.assertEqual(v._ios_source_matcher(source), {})


class FiniteIosValidationTest(unittest.TestCase):
    _validate = staticmethod(QtValidationTest._validate)

    @staticmethod
    def _observation_sources(expression='"quality_" + properties.quality.rawValue'):
        return {
            "iphone/Maps/Models.swift": 'enum MikshatObservationQuality: String {\n  case good, low\n}',
            "iphone/Maps/Views.swift": 'class ObservationCell {\n  label.text = L(' + expression + ')\n}',
        }

    def test_finite_enum_values_are_checked_at_their_consumer(self):
        result, output = self._validate(
            {"quality_good": "apple-maps"}, self._observation_sources(),
        )
        self.assertEqual(result, 1, output)
        self.assertIn('quality_low at ', output)
        self.assertIn('Views.swift:2', output)
        self.assertNotIn('- quality_ at ', output)

    def test_enum_family_still_requires_the_exact_apple_target(self):
        result, output = self._validate(
            {"quality_good": "apple-maps", "quality_low": "apple-chart"},
            self._observation_sources(),
        )
        self.assertEqual(result, 1, output)
        self.assertIn('quality_low (apple-maps)', output)
        self.assertIn('quality_low (apple-chart)', output)

    def test_unconsumed_enum_does_not_keep_definitions_alive(self):
        sources = self._observation_sources()
        sources.pop("iphone/Maps/Views.swift")
        result, output = self._validate({"quality_good": "apple-maps"}, sources)
        self.assertEqual(result, 1, output)
        self.assertIn('no longer used in the codebase', output)

    def test_unrelated_raw_value_expression_is_not_treated_as_an_observation(self):
        result, output = self._validate(
            {"quality_good": "apple-maps"},
            self._observation_sources('"quality_" + unrelated.rawValue'),
        )
        self.assertEqual(result, 1, output)
        self.assertIn('no longer used in the codebase', output)

    def test_unknown_catalog_suffix_is_not_blessed_by_the_family(self):
        result, output = self._validate(
            {"quality_good": "apple-maps", "quality_low": "apple-maps", "quality_unused": "apple-maps"},
            self._observation_sources(),
        )
        self.assertEqual(result, 1, output)
        self.assertIn('- quality_unused', output)
        self.assertIn('no longer used in the codebase', output)

    def test_density_and_conditional_trend_resolve_all_finite_cases(self):
        sources = {
            "iphone/Maps/Models.swift": ('enum MikshatObservationDensity: String {\n case light, unknown\n}\n'
                                        'enum MikshatObservationTrend: String {\n case increasing, decreasing, unknown\n}'),
            "iphone/Maps/Views.swift": ('class ObservationCell {\n'
                                       ' let trendKey = feature.kind == .water && properties.trend == .decreasing ? "receding" : properties.trend.rawValue\n'
                                       ' L("density_" + (properties.density ?? .unknown).rawValue)\n'
                                       ' L("trend_" + trendKey)\n}'),
        }
        definitions = {key: "apple-maps" for key in (
            "density_light", "density_unknown", "trend_increasing", "trend_decreasing", "trend_unknown", "trend_receding",
        )}
        result, output = self._validate(definitions, sources)
        self.assertEqual(result, 0, output)

    def test_prayer_keys_come_from_the_actual_enum_and_consumer(self):
        sources = {
            "iphone/Maps/Models.swift": ('enum MikshatPrayer: String {\n case dawn, sunset = "evening"\n'
                                        ' var localizationKey: String { "prayer_" + rawValue }\n}'),
            "iphone/Maps/Views.swift": 'class MikshatPrayerTimesView { label.text = L(prayer.localizationKey) }',
        }
        result, output = self._validate({"prayer_dawn": "apple-maps", "prayer_evening": "apple-maps"}, sources)
        self.assertEqual(result, 0, output)
        sources["iphone/Maps/Views.swift"] = 'class Unrelated { label.text = L(prayer.localizationKey) }'
        result, output = self._validate({"prayer_dawn": "apple-maps"}, sources)
        self.assertEqual(result, 1, output)
        self.assertIn('no longer used in the codebase', output)

    def test_missing_helper_key_is_rejected_with_its_source_line(self):
        result, output = self._validate({}, {
            "iphone/Maps/Views.swift": 'MikshatObservationPresentation.field(\n "missing", value: "text")',
        })
        self.assertEqual(result, 1, output)
        self.assertIn('- missing at ', output)
        self.assertIn('Views.swift:2', output)


class WeatherMatcherTest(unittest.TestCase):
    def test_condition_assignments_keep_their_source_lines(self):
        source = (
            '// Header\n'
            'struct MikshatWeatherCondition {\n'
            '  let symbol = "not_a_key"\n'
            '  init() {\n'
            '    case 0: name = "clear"; symbol = "sun.max.fill"\n'
            '    default: name = "unknown"\n'
            '    localizationKey = "mikshat_weather_condition_" + name\n'
            '  }\n'
            '}\n'
        )
        self.assertEqual(v._ios_source_matcher(source), {
            "mikshat_weather_condition_clear": 4,
            "mikshat_weather_condition_unknown": 5,
        })

    def test_wind_direct_keys_and_direction_table(self):
        source = (
            'struct MikshatWeatherWind {\n'
            '  init() {\n'
            '    localizationKey = "mikshat_weather_wind_calm"\n'
            '    localizationKey = "mikshat_weather_wind_unavailable"\n'
            '    let directions = ["n",\n'
            '                      "ne", "e"]\n'
            '    localizationKey = "mikshat_weather_wind_" + directions[index]\n'
            '  }\n'
            '}\n'
        )
        self.assertEqual(v._ios_source_matcher(source), {
            "mikshat_weather_wind_calm": 2,
            "mikshat_weather_wind_unavailable": 3,
            "mikshat_weather_wind_n": 4,
            "mikshat_weather_wind_ne": 5,
            "mikshat_weather_wind_e": 5,
        })

    def test_unrelated_types_and_literals_are_ignored(self):
        source = (
            'let example = "mikshat_weather_condition_outside"\n'
            'struct OtherCondition {\n'
            '  name = "unrelated"\n'
            '  localizationKey = "mikshat_weather_condition_" + name\n'
            '}\n'
            'struct MikshatWeatherCondition {\n'
            '  let symbol = "mikshat_weather_condition_not_a_name"\n'
            '  localizationKey = "mikshat_weather_condition_" + name\n'
            '}\n'
            'struct OtherWind {\n'
            '  localizationKey = "mikshat_weather_wind_unrelated"\n'
            '}\n'
        )
        self.assertEqual(v._ios_source_matcher(source), {})

    def test_unconsumed_name_and_direction_tables_are_ignored(self):
        source = (
            'struct MikshatWeatherCondition {\n'
            '  name = "unused"\n'
            '}\n'
            'struct MikshatWeatherWind {\n'
            '  let directions = ["unused"]\n'
            '}\n'
        )
        self.assertEqual(v._ios_source_matcher(source), {})

    def test_weather_references_belong_to_maps_apple_target(self):
        source = (
            'struct MikshatWeatherCondition {\n'
            '  name = "clear"\n'
            '  localizationKey = "mikshat_weather_condition_" + name\n'
            '}\n'
        )
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            weather = root / "iphone/Maps/UI/Mikshat/Weather/MikshatWeatherData.swift"
            weather.parent.mkdir(parents=True)
            weather.write_text(source, encoding="utf-8")
            for name in ("libs", "qt", "android", "iphone/CoreApi"):
                (root / name).mkdir(parents=True, exist_ok=True)
            with patch.object(v, "_REPO_ROOT", root):
                apple = v.scan_apple_targets({})
                strict = v.scan_all(v._STRICT_SCANNERS)
        key = "mikshat_weather_condition_clear"
        self.assertEqual(set(apple["apple-maps"]), {key})
        self.assertEqual(apple["apple-infoplist"], {})
        self.assertEqual(apple["apple-chart"], {})
        self.assertIn(key, strict["ios"])
        self.assertEqual(apple["apple-maps"][key].line_number, 1)
        self.assertEqual(v.find_overtagged_targets({key: {"apple-maps"}}, apple), [])



class AndroidMatcherTest(unittest.TestCase):
    def test_r_string_java_kotlin(self):
        match = v._regex_matcher(v._ANDROID_R_RE)
        self.assertEqual(
            match("context.getString(R.string.color_picker_hex_label)"),
            {"color_picker_hex_label":0},
        )
        self.assertEqual(match("R.plurals.count"), {"count":0})

    def test_android_framework_resource_is_ignored(self):
        match = v._regex_matcher(v._ANDROID_R_RE)
        self.assertEqual(match("android.R.string.ok"), {})

    def test_r_string_ternary_both_branches(self):
        match = v._regex_matcher(v._ANDROID_R_RE)
        self.assertEqual(match("getString(b ? R.string.x : R.string.y)"), {"x":0, "y":0})

    def test_xml_string_refs(self):
        match = v._xml_matcher(v._ANDROID_XML_RE)
        self.assertEqual(match('android:text="@string/foo"'), {"foo":0})
        self.assertEqual(match("@plurals/bar"), {"bar":0})

    def test_xml_comments_are_ignored(self):
        match = v._xml_matcher(v._ANDROID_XML_RE)
        self.assertEqual(match('<!-- android:text="@string/unused" -->'), {})

    def test_xml_comments_preserve_reference_lines(self):
        match = v._xml_matcher(v._ANDROID_XML_RE)
        source = (
            '<!-- First line\n'
            '     Second line\n'
            '     android:text="@string/unused" -->\n'
            '<TextView android:text="@string/real"/>\n'
        )
        self.assertEqual(match(source), {"real": 3})


class AndroidResourceValidationTest(unittest.TestCase):
    _validate = staticmethod(QtValidationTest._validate)

    def test_java_kotlin_literals_include_project_namespaces_and_resource_kinds(self):
        source = ('getString(R.string.message);\n'
                  'resources.getQuantityString(R.plurals.count, count)\n'
                  'app.organicmaps.sdk.R.string.type_amenity_atm\n'
                  'android.R.string.ok\n'
                  'com.google.android.material.R.string.library_text')
        self.assertEqual(v._android_resource_matcher(source), {
            "string/message": 0, "plurals/count": 1, "string/type_amenity_atm": 2,
        })

    def test_comments_and_quoted_examples_are_not_android_consumers(self):
        source = ('// R.string.commented\n'
                  'String example = "R.string.example";\n'
                  'R.string.actual; /* R.plurals.commented */')
        self.assertEqual(v._android_resource_matcher(source), {"string/actual": 2})

    def test_foreign_r_import_is_not_assumed_to_be_this_projects_resources(self):
        source = ('import third.party.R;\n'
                  'R.string.external;\n'
                  'app.organicmaps.sdk.R.string.local')
        self.assertEqual(v._android_resource_matcher(source), {"string/local": 2})

    def test_commented_or_quoted_foreign_import_cannot_hide_a_missing_resource(self):
        examples = (
            '/*\nimport third.party.R;\n*/\n',
            '// import third.party.R;\n',
            'String example = "import third.party.R;";\n',
            'val example = """a quoted marker "\nimport third.party.R\n"""\n',
        )
        for prefix in examples:
            with self.subTest(prefix=prefix):
                source = prefix + 'setMessage(R.string.missing);'
                self.assertEqual(v._android_resource_matcher(source), {"string/missing": prefix.count('\n')})

    def test_nested_kotlin_comments_cannot_expose_a_fake_foreign_import(self):
        source = '/* outer\n/* inner */\nimport third.party.R\n*/\nR.string.missing'
        self.assertEqual(v._android_resource_matcher(source, kotlin=True), {"string/missing": 4})

    def test_java_comment_markers_do_not_nest(self):
        source = '/* ordinary Java /* marker */\nR.string.missing;'
        self.assertEqual(v._android_resource_matcher(source), {"string/missing": 1})

    def test_java_text_block_escaped_quotes_do_not_expose_a_fake_import(self):
        prefix = 'String example = """\ntext ' + '\\' + '"""\nimport third.party.R;\n""";\n'
        self.assertEqual(v._android_resource_matcher(prefix + 'R.string.missing;'), {
            "string/missing": prefix.count('\n'),
        })

    def test_kotlin_raw_string_backslash_does_not_escape_its_closing_quotes(self):
        source = 'val example = """text ' + '\\' + '"""\nR.string.missing'
        self.assertEqual(v._android_resource_matcher(source, kotlin=True), {"string/missing": 1})

    def test_character_literals_do_not_open_strings_or_comments(self):
        source = "char quote = '\"'; R.string.missing; char slash = '/';"
        self.assertEqual(v._android_resource_matcher(source), {"string/missing": 0})

    def test_project_kotlin_r_alias_requires_its_actual_import(self):
        source = ('import app.organicmaps.sdk.R as SdkR\n'
                  'getString(SdkR.string.core_my_position)\n'
                  'getQuantityString(SdkR.plurals.count, n)\n'
                  'OtherR.string.unrelated\n'
                  'external.SdkR.string.also_unrelated')
        self.assertEqual(v._android_resource_matcher(source), {
            "string/core_my_position": 1, "plurals/count": 2,
        })
        self.assertEqual(v._android_resource_matcher(source.split('\n', 1)[1]), {})

    def test_foreign_kotlin_alias_does_not_suppress_bare_project_r(self):
        source = ('import third.party.R as ForeignR\n'
                  'ForeignR.string.external\n'
                  'R.string.missing')
        self.assertEqual(v._android_resource_matcher(source), {"string/missing": 2})

    def test_commented_project_alias_does_not_register_a_resource_owner(self):
        source = ('/* import app.organicmaps.sdk.R as SdkR */\n'
                  'SdkR.string.unrelated\n'
                  'R.string.actual')
        self.assertEqual(v._android_resource_matcher(source), {"string/actual": 2})

    def test_fake_foreign_import_missing_resource_fails_validation(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.java": '/*\nimport third.party.R;\n*/\nsetMessage(R.string.missing);',
        })
        self.assertEqual(result, 1, output)
        self.assertIn('- string/missing at ', output)
        self.assertIn('Activity.java:4', output)

    def test_project_alias_missing_resource_fails_validation(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.kt": 'import app.organicmaps.sdk.R as SdkR\ngetString(SdkR.string.missing)',
        })
        self.assertEqual(result, 1, output)
        self.assertIn('- string/missing at ', output)
        self.assertIn('Activity.kt:2', output)

    def test_xml_resource_names_are_normalized_without_truncating_dots(self):
        source = ('<!-- @string/commented -->\n'
                  '<TextView tools:text="@string/type.amenity.atm"\n'
                  '          android:text="@android:string/ok"\n'
                  '          custom:label="@plurals/count"/>')
        self.assertEqual(v._android_resource_matcher(source, xml=True), {
            "string/type_amenity_atm": 1, "plurals/count": 3,
        })

    def test_missing_android_resource_reports_the_literal_consumer_line(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.java": '// Header\nsetMessage(R.string.missing);',
        })
        self.assertEqual(result, 1, output)
        self.assertIn('referenced by Android but missing from its resource sources', output)
        self.assertIn('- string/missing at ', output)
        self.assertIn('Activity.java:2', output)

    def test_catalog_definition_works_before_generated_xml_exists(self):
        result, output = self._validate({"contour_error": "android-app"}, {
            "android/app/src/main/java/Activity.java": 'setMessage(R.string.contour_error);',
        })
        self.assertEqual(result, 0, output)

    def test_stale_generated_xml_cannot_hide_a_deleted_catalog_definition(self):
        sources = {
            "android/app/src/main/java/Activity.java": 'setMessage(R.string.deleted);',
            "android/app/src/main/res/values/strings.xml": '<resources><string name="deleted">Stale</string></resources>',
        }
        result, output = self._validate({}, sources)
        self.assertEqual(result, 1, output)
        self.assertIn('- string/deleted at ', output)

    def test_untranslated_manual_and_handwritten_module_strings_are_valid_sources(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.java": 'R.string.preference; R.plurals.count; R.string.alias; R.string.app_name;',
            "android/app/src/main/res/values/donottranslate.xml": (
                '<resources><string name="preference" translatable="false">Pref</string>'
                '<plurals name="count"><item quantity="other">%d</item></plurals>'
                '<item type="string" name="alias">@string/preference</item></resources>'
            ),
            "android/wear/src/main/res/values/strings.xml": '<resources><string name="app_name">Maps</string></resources>',
        })
        self.assertEqual(result, 0, output)

    def test_type_catalog_supplies_java_underscores_and_xml_dotted_names(self):
        result, output = self._validate({}, {
            "data/strings/types_strings.txt": '[[Types]]\n\n[type.amenity.atm]\nen = ATM\n',
            "android/app/src/main/java/Activity.kt": 'val name = app.organicmaps.sdk.R.string.type_amenity_atm',
            "android/app/src/main/res/layout/preview.xml": '<TextView text="@string/type.amenity.atm"/>',
        })
        self.assertEqual(result, 0, output)

    def test_generated_type_xml_is_not_a_source_of_truth(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.java": 'R.string.type_deleted;',
            "android/sdk/src/main/res/values/types_strings.xml": '<resources><string name="type.deleted">Stale</string></resources>',
        })
        self.assertEqual(result, 1, output)
        self.assertIn('- string/type_deleted at ', output)

    def test_gradle_resvalues_are_resource_definitions(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.java": 'R.string.app_id; R.string.flavor_name;',
            "android/app/build.gradle": (
                'variant.makeResValueKey("string", "app_id")\n'
                'resValue "string", "flavor_name", "Web"\n'
            ),
        })
        self.assertEqual(result, 0, output)

    def test_commented_gradle_values_do_not_define_resources(self):
        source = ('// resValue "string", "deleted", "Old"\n'
                  '/* variant.makeResValueKey("string", "also_deleted") */\n'
                  'resValue("string", "active", "Text")')
        self.assertEqual(v._android_gradle_resources(source), {"string/active"})

    def test_unrelated_resource_types_do_not_define_string_fields(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.java": 'R.string.items;',
            "android/app/src/main/res/values/arrays.xml": '<resources><string-array name="items"><item>Text</item></string-array></resources>',
        })
        self.assertEqual(result, 1, output)
        self.assertIn('- string/items at ', output)

    def test_string_and_plural_resource_types_are_checked_separately(self):
        result, output = self._validate({}, {
            "android/app/src/main/java/Activity.java": 'R.string.count;',
            "android/app/src/main/res/values/quantities.xml": '<resources><plurals name="count"><item quantity="other">%d</item></plurals></resources>',
        })
        self.assertEqual(result, 1, output)
        self.assertIn('- string/count at ', output)


class PlistAndXibMatcherTest(unittest.TestCase):
    def test_plist_key(self):
        match = v._xml_matcher(v._IOS_PLIST_KEY_RE)
        self.assertEqual(
            match("<key>NSLocationWhenInUseUsageDescription</key>"),
            {"NSLocationWhenInUseUsageDescription": 0},
        )

    def test_plist_unrelated_key_is_ignored(self):
        match = v._xml_matcher(v._IOS_PLIST_KEY_RE)
        self.assertEqual(match("<key>CFBundleExecutable</key>"), {})

    def test_plist_display_name_is_localizable(self):
        match = v._xml_matcher(v._IOS_PLIST_KEY_RE)
        self.assertEqual(match("<key>CFBundleDisplayName</key>"), {"CFBundleDisplayName": 0})

    def test_plist_title_value(self):
        match = v._xml_matcher(v._IOS_PLIST_TITLE_RE)
        self.assertEqual(
            match("<key>UIApplicationShortcutItemTitle</key>\n<string>route</string>"),
            {"route": 1},
        )

    def test_multiline_localized_attribute(self):
        match = v._xml_matcher(v._IOS_XML_RE)
        source = (
            '<userDefinedRuntimeAttribute\n'
            '  keyPath="localizedText"\n'
            '  value="some_key"/>\n'
        )
        self.assertEqual(match(source), {"some_key": 2})

    def test_xib_localized_value(self):
        match = v._xml_matcher(v._IOS_XML_RE)
        attribute = '<userDefinedRuntimeAttribute type="string" keyPath="localizedText" value="some_key"/>'
        self.assertEqual(match(attribute), {"some_key": 0})

    def test_xib_unrelated_value_is_ignored(self):
        match = v._xml_matcher(v._IOS_XML_RE)
        self.assertEqual(
            match('<constraint firstAttribute="width" value="42"/>'), {}
        )


class ScanTreeTest(unittest.TestCase):
    def test_walks_files_once_and_excludes_build_output(self):
        with tempfile.TemporaryDirectory() as directory:
            with open(os.path.join(directory, "a.kt"), "w") as source:
                source.write("val t = getString(R.string.kotlin_key)\n")

            resources = os.path.join(directory, "res", "layout")
            os.makedirs(resources)
            with open(os.path.join(resources, "main.xml"), "w") as source:
                source.write('<TextView android:text="@string/xml_key"/>\n')

            build = os.path.join(directory, "build")
            os.makedirs(build)
            with open(os.path.join(build, "stale.kt"), "w") as source:
                source.write("R.string.stale_key\n")

            with open(os.path.join(directory, "ignore.txt"), "w") as source:
                source.write("@string/ignored_extension\n")

            references = v.scan_referenced_keys(directory, v._SCANNERS["android"])
        self.assertEqual(references.keys(), {"kotlin_key", "xml_key"})

    def test_reports_the_original_file_and_line_after_xml_comments(self):
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "Main.storyboard")
            with open(path, "w") as source:
                source.write(
                    '<!-- First line\n'
                    'Second line -->\n'
                    '<userDefinedRuntimeAttribute\n'
                    '  keyPath="localizedText" value="missing_key"/>\n'
                )
            references = v.scan_referenced_keys(directory, v._SCANNERS["ios"])
            with patch("builtins.print") as output:
                self.assertEqual(
                    v.report_references("missing from strings.txt", ["missing_key"], references),
                    1,
                )
            output.assert_any_call(f"- missing_key at {path}:4")

    def test_read_errors_fail_the_scan(self):
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "source.kt")
            with open(path, "w") as source:
                source.write("R.string.key\n")
            with patch("builtins.open", side_effect=OSError("unreadable")):
                with self.assertRaises(OSError):
                    v.scan_referenced_keys(directory, v._SCANNERS["android"])

    def test_directory_errors_fail_the_scan(self):
        with patch("os.scandir", side_effect=OSError("unreadable")):
            with self.assertRaises(OSError):
                v.scan_referenced_keys("missing", v._SCANNERS["android"])

    def test_invalid_utf8_fails_the_scan(self):
        with tempfile.TemporaryDirectory() as directory:
            with open(os.path.join(directory, "source.kt"), "wb") as source:
                source.write(b"\xff")
            with self.assertRaises(UnicodeDecodeError):
                v.scan_referenced_keys(directory, v._SCANNERS["android"])


class StrictMatcherTest(unittest.TestCase):
    """The undefined-key direction must only accept literals that are always keys."""

    @staticmethod
    def _match(scanner_name, extension, text):
        keys = set()
        for extensions, matcher in v._STRICT_SCANNERS[scanner_name]:
            if extension in extensions:
                keys |= matcher(text).keys()
        return keys

    def test_core_accepts_only_the_localization_accessor(self):
        self.assertEqual(self._match("core", ".cpp", 'GetLocalizedString("k")'), {"k"})
        # GetString() is also an unrelated overload on other classes.
        self.assertEqual(self._match("core", ".cpp", 'x.GetString("lang")'), set())

    def test_core_accepts_dynamic_category_definitions(self):
        line = (
            'DisplayedCategories::DisplayedCategories() {'
            'm_keys = {"category_bank", "category_children"};}'
        )
        self.assertEqual(
            self._match("core", ".cpp", line),
            {"category_bank", "category_children"},
        )

    def test_android_is_not_scanned(self):
        # R.string may resolve to donottranslate.xml or a framework resource.
        self.assertNotIn("android", v._STRICT_SCANNERS)

    def test_plist_accepts_the_shortcut_title_only(self):
        plist = (
            "<key>NSLocationWhenInUseUsageDescription</key>\n"
            "<key>UIApplicationShortcutItemTitle</key>\n<string>route</string>"
        )
        self.assertEqual(self._match("ios", ".plist", plist), {"route"})

    def test_ios_accepts_localized_storyboard_attributes(self):
        attribute = '<userDefinedRuntimeAttribute keyPath="localizedText" value="key"/>'
        self.assertEqual(self._match("ios", ".storyboard", attribute), {"key"})


class TagCoverageTest(unittest.TestCase):
    @staticmethod
    def _referenced(core=(), android=(), ios=()):
        return {
            "core": {c: v.SourceReference("core", i) for (i,c) in enumerate(core)},
            "android": {a: v.SourceReference("android", i) for(i, a) in enumerate(android)},
            "ios": {ios: v.SourceReference("ios", i) for (i, ios) in enumerate(ios)},
        }

    def test_android_reference_justifies_android_tag(self):
        referenced = self._referenced(android=["k"])
        self.assertEqual(v.find_overtagged({"k": {"android-app", "apple-maps"}}, referenced), [])

    def test_android_tag_without_android_reference(self):
        referenced = self._referenced(ios=["k"])
        self.assertEqual(
            v.find_overtagged({"k": {"android-app", "apple-maps"}}, referenced), ["k (android)"]
        )

    def test_core_reference_justifies_android_tag(self):
        referenced = self._referenced(core=["core_k"])
        self.assertEqual(
            v.find_overtagged({"core_k": {"android-sdk", "apple-maps"}}, referenced), []
        )

    def test_untagged_definition_promises_nothing(self):
        self.assertEqual(v.find_overtagged({"k": set()}, self._referenced()), [])

    def test_android_tag_covers_android_reference(self):
        referenced = self._referenced(android=["k"])
        self.assertEqual(
            v.find_undertagged(
                {"k": {"android-app", "apple-maps"}}, referenced, {}
            ),
            [],
        )

    def test_android_reference_without_android_tag(self):
        referenced = self._referenced(android=["k"])
        self.assertEqual(
            v.find_undertagged({"k": {"apple-maps"}}, referenced, {}),
            ["k (android)"],
        )

    def test_conservative_core_reference_alone_demands_no_tag(self):
        referenced = self._referenced(core=["core_k"])
        self.assertEqual(v.find_undertagged({"core_k": {}}, referenced, {}), [])

    def test_strict_core_reference_demands_android_tag(self):
        referenced = self._referenced(core=["core_k"])
        self.assertEqual(
            v.find_undertagged({"core_k": {"apple-maps"}},
                               referenced,
                               {"core_k": v.SourceReference("core", 1)}),
            ["core_k (android)"],
        )


class TargetTagCoverageTest(unittest.TestCase):
    @staticmethod
    def _referenced(maps=(), chart=(), infoplist=()):
        return {
            "apple-maps": {m: v.SourceReference("maps", i) for (i,m) in enumerate(maps)},
            "apple-chart": {c: v.SourceReference("chart", i) for(i, c) in enumerate(chart)},
            "apple-infoplist": {info: v.SourceReference("chart", i) for (i, info) in enumerate(infoplist)},
        }

    def test_exact_target_tags(self):
        tags = {
            "maps_key": {"apple-maps"},
            "chart_key": {"apple-chart"},
            "plist_key": {"apple-infoplist"},
        }
        referenced = self._referenced(
            maps=["maps_key"], chart=["chart_key"], infoplist=["plist_key"]
        )
        self.assertEqual(v.find_overtagged_targets(tags, referenced), [])
        self.assertEqual(v.find_undertagged_targets(tags, referenced), [])

    def test_wrong_target_is_reported_in_both_directions(self):
        tags = {"collections": {"apple-chart"}}
        referenced = self._referenced(maps=["collections"])
        self.assertEqual(
            v.find_overtagged_targets(tags, referenced),
            ["collections (apple-chart)"],
        )
        self.assertEqual(
            v.find_undertagged_targets(tags, referenced),
            ["collections (apple-maps)"],
        )


class ReportTest(unittest.TestCase):
    def test_no_keys_is_not_a_failure(self):
        self.assertEqual(v.report("unused", []), 0)

    def test_keys_are_a_failure(self):
        with patch("builtins.print"):
            self.assertEqual(v.report("unused", ["a", "b"]), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
