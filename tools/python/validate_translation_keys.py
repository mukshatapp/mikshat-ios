#!/usr/bin/env python3
"""Check that data/strings/strings.txt and the source code agree on translation keys.

A definition nothing references is dead weight, its tags must include every OS
that references it, and a key the code asks for but no definition provides is
shown to the user raw. Apple tags are also checked against the exact generated
target because an incorrect tag still compiles but omits the runtime resource.

The scanner is owned by Organic Maps because it encodes the repository layout
and the project-specific C++, Qt, Android, and iOS localization accessors. The
unused-key scan deliberately over-approximates references so it cannot suggest
deleting a live string. Missing-key and exact-target checks use only reference
forms whose ownership is unambiguous. Android references are also checked against
catalogs, handwritten resource XML and Gradle-generated values. Module ownership
remains a build check because applications may use resources from dependencies.

types_strings.txt and sound.txt primarily serve runtime-built feature-type and
turn-direction keys. Their catalogs are covered by format and regeneration checks;
this usage scan covers only strings.txt.
"""

import os
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from dataclasses import dataclass

_REPO_ROOT = Path(__file__).resolve().parents[2]

# How Organic Maps source code references localized strings by literal key.
_CORE_RE = re.compile(r'\bGetLocalizedString\(\s*"([^"]+)"')
# StringsBundle::GetString() may receive a ternary expression, so every literal in the
# call is a possible key. Matching the bare name also catches unrelated GetString()
# overloads; this conservative matcher is used only to avoid unsafe deletion advice.
_CORE_BUNDLE_CALL_RE = re.compile(r"\bGetString\(([^)]*)\)")
_CORE_LITERAL_RE = re.compile(r'"([A-Za-z0-9_]+)"')
# DisplayedCategories owns keys that Android and iOS resolve dynamically.
_CATEGORY_LIST_RE = re.compile(
    r"DisplayedCategories::DisplayedCategories\b.*?\bm_keys\s*=\s*\{([^}]*)\}",
    re.DOTALL,
)
# Tr() resolves IDs; QT_TRID_NOOP marks IDs stored for later lookup.
_QT_RE = re.compile(r'\b(?:Tr|QT_TRID_NOOP|QT_TRID_N_NOOP)\s*\(\s*"([^"]+)"')
# Exclude explicit references to Android framework resources.
_ANDROID_R_RE = re.compile(r"(?<!android\.)\bR\.(?:string|plurals)\.(\w+)")
_ANDROID_XML_RE = re.compile(r"@(?:string|plurals)/([\w.]+)")
# The Android missing-resource direction accepts bare R or this project's explicit
# namespaces. Framework and third-party R classes own resources outside this tree.
_ANDROID_RESOURCE_R_RE = re.compile(
    r"(?<![\w.])(?:(app\.organicmaps(?:\.\w+)*)\.)?R\.(string|plurals)\.(\w+)"
)
_ANDROID_RESOURCE_XML_RE = re.compile(
    r"@(?:app\.organicmaps(?:\.\w+)*:)?(string|plurals)/([\w.]+)"
)
_ANDROID_GRADLE_RESOURCE_RE = re.compile(
    r"\b(?:resValue\s*(?:\(\s*)?|makeResValueKey\s*\(\s*)"
    r"[\"'](string|plurals)[\"']\s*,\s*[\"']([\w.]+)[\"']"
)
# L() accepts literal keys and ternaries, including conditions with nested calls.
_IOS_L_CALL_RE = re.compile(r"\bL\s*\(")
_IOS_LITERAL_RE = re.compile(r'@?"(\w+)"')
_IOS_NS_RE = re.compile(r'\bNSLocalizedString\(\s*@?"(\w+)"')
_SOURCE_TOKEN_RE = re.compile(r'@?"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/', re.DOTALL)
# Weather models deliberately retain keys until UIKit localizes them. Only these
# two known producers and their actual localizationKey assignments own these IDs.
_IOS_WEATHER_TYPES_RE = re.compile(
    r"^struct MikshatWeather(Condition|Wind)\s*\{(.*?)^\}", re.MULTILINE | re.DOTALL
)
_IOS_WEATHER_CONDITION_PREFIX_RE = re.compile(
    r'\blocalizationKey\s*=\s*"(mikshat_weather_condition_)"\s*\+\s*name\b'
)
_IOS_WEATHER_CONDITION_NAME_RE = re.compile(r'\bname\s*=\s*"(\w+)"')
_IOS_WEATHER_WIND_KEY_RE = re.compile(r'\blocalizationKey\s*=\s*"(mikshat_weather_wind_\w+)"')
_IOS_WEATHER_WIND_PREFIX_RE = re.compile(
    r'\blocalizationKey\s*=\s*"(mikshat_weather_wind_)"\s*\+\s*directions\s*\['
)
_IOS_WEATHER_WIND_DIRECTIONS_RE = re.compile(r"\blet\s+directions\s*=\s*\[([^\]]*)\]")
_IOS_XML_RE = re.compile(
    r"<userDefinedRuntimeAttribute\b"
    r'(?=[^>]*\bkeyPath="localized(?:Text|Placeholder)")'
    r'(?=[^>]*\bvalue="(\w+)")[^>]*/?>'
)
# Info.plist localizes both key names (the usage-description family) and some values
# (a shortcut item's title is itself a key looked up in InfoPlist.strings).
_IOS_PLIST_KEY_RE = re.compile(r"<key>(\w*UsageDescription|CFBundleDisplayName)</key>")
_IOS_PLIST_TITLE_RE = re.compile(
    r"<key>UIApplicationShortcutItemTitle</key>\s*<string>(\w+)</string>"
)
_XML_COMMENT_RE = re.compile(r"<!--.*?-->", re.DOTALL)


@dataclass
class SourceReference:
    filename: str
    line_number: int


def _match_references(text, regex, literal_regex=None) -> dict[str, int]:
    """Return keys and their zero-based lines, optionally extracting literals from a call or list."""
    references = {}
    line_number = 0
    previous_position = 0
    for match in regex.finditer(text):
        if literal_regex is None:
            keys = [(match.group(1), match.start(1))]
        else:
            keys = [
                (literal.group(1), match.start(1) + literal.start(1))
                for literal in literal_regex.finditer(match.group(1))
            ]
        for key, position in keys:
            # Matches are ordered, so count each interval once instead of rescanning prefixes.
            line_number += text.count("\n", previous_position, position)
            previous_position = position
            references[key] = line_number
    return references


def _regex_matcher(*regexes):
    """Build a matcher that combines key references from each regex's first capture group."""

    def match(text) -> dict[str, int]:
        references = {}
        for regex in regexes:
            references.update(_match_references(text, regex))
        return references

    return match


def _xml_matcher(*regexes):
    match = _regex_matcher(*regexes)

    def match_xml(text) -> dict[str, int]:
        # Keep the original line numbers when discarding commented-out references.
        return match(_XML_COMMENT_RE.sub(lambda m: "\n" * m.group(0).count("\n"), text))

    return match_xml


def _core_source_matcher(text) -> dict[str, int]:
    references = _match_references(text, _CORE_RE)
    references.update(_category_source_matcher(text))
    references.update(_match_references(text, _CORE_BUNDLE_CALL_RE, _CORE_LITERAL_RE))
    return references


def _category_source_matcher(text) -> dict[str, int]:
    return _match_references(text, _CATEGORY_LIST_RE, _CORE_LITERAL_RE)


def _ios_weather_source_matcher(text) -> dict[str, int]:
    references = {}
    for match in _IOS_WEATHER_TYPES_RE.finditer(text):
        kind, body = match.groups()
        line_offset = text.count("\n", 0, match.start(2))
        if kind == "Condition":
            prefix = _IOS_WEATHER_CONDITION_PREFIX_RE.search(body)
            keys = _match_references(body, _IOS_WEATHER_CONDITION_NAME_RE) if prefix else {}
            keys = {prefix.group(1) + key: line for key, line in keys.items()} if prefix else {}
        else:
            keys = _match_references(body, _IOS_WEATHER_WIND_KEY_RE)
            prefix = _IOS_WEATHER_WIND_PREFIX_RE.search(body)
            if prefix:
                directions = _match_references(body, _IOS_WEATHER_WIND_DIRECTIONS_RE, _IOS_LITERAL_RE)
                keys.update({prefix.group(1) + key: line for key, line in directions.items()})
        references.update({key: line + line_offset for key, line in keys.items()})
    return references


def _balanced_end(text, start):
    """Find the end of a Swift/C-family delimited expression, skipping literals and comments."""
    closing = {"(": ")", "[": "]", "{": "}"}
    stack = [closing[text[start]]]
    position = start + 1
    while position < len(text):
        token = _SOURCE_TOKEN_RE.match(text, position)
        if token:
            position = token.end()
            continue
        character = text[position]
        if character in closing:
            stack.append(closing[character])
        elif character == stack[-1]:
            stack.pop()
            if not stack:
                return position + 1
        position += 1
    return None


def _call_arguments(text, regex):
    for match in regex.finditer(text):
        opening = match.end() - 1
        end = _balanced_end(text, opening)
        if end is not None:
            yield text[opening + 1:end - 1], opening + 1


def _first_argument(text):
    position = 0
    while position < len(text):
        token = _SOURCE_TOKEN_RE.match(text, position)
        if token:
            position = token.end()
            continue
        if text[position] in "([{":
            end = _balanced_end(text, position)
            if end is None:
                break
            position = end
            continue
        if text[position] == ",":
            return text[:position]
        position += 1
    return text


def _named_argument(text, name):
    offset = 0
    while offset < len(text):
        argument = _first_argument(text[offset:])
        label = re.match(r"\s*" + re.escape(name) + r"\s*:\s*", argument)
        if label:
            return argument[label.end():], offset + label.end()
        offset += len(argument) + 1
    return "", 0


def _literal_key_expression(text, offset=0):
    """Extract only complete keys: literals or the value branches of a ternary.

    Literals in a condition or in a concatenation are not complete translation IDs.
    Finite enum concatenations are resolved separately from their typed producers.
    """
    # A trailing source comment does not change the value of a literal expression.
    text = _SOURCE_TOKEN_RE.sub(
        lambda match: re.sub(r"[^\n]", " ", match.group(0))
        if match.group(0).startswith(("//", "/*")) else match.group(0), text,
    )
    leading = len(text) - len(text.lstrip())
    offset += leading
    text = text.strip()
    while text.startswith("(") and _balanced_end(text, 0) == len(text):
        text, offset = text[1:-1], offset + 1
        leading = len(text) - len(text.lstrip())
        text, offset = text.strip(), offset + leading
    literal = _IOS_LITERAL_RE.fullmatch(text)
    if literal:
        return {literal.group(1): offset + literal.start(1)}
    question = None
    nested = 0
    position = 0
    while position < len(text):
        token = _SOURCE_TOKEN_RE.match(text, position)
        if token:
            position = token.end()
            continue
        character = text[position]
        if character in "([{":
            end = _balanced_end(text, position)
            if end is None:
                return {}
            position = end
            continue
        if (character == "?" and text[max(0, position - 1):position + 2].count("?") == 1
                and not re.search(r"\b(?:as|try)$", text[:position])):
            # Optional chaining is not the ternary operator.
            if position + 1 < len(text) and text[position + 1] not in ".[(":
                if question is None:
                    question = position
                else:
                    nested += 1
        elif character == ":" and question is not None:
            if nested:
                nested -= 1
            else:
                return (_literal_key_expression(text[question + 1:position], offset + question + 1)
                        | _literal_key_expression(text[position + 1:], offset + position + 1))
        position += 1
    return {}


def _swift_type_bodies(text):
    for match in re.finditer(r"\b(?:class|struct|enum)\s+(\w+)[^{\n]*\{", text):
        end = _balanced_end(text, match.end() - 1)
        if end is not None:
            yield match.group(1), text[match.end():end - 1], match.end()


def _swift_function_bodies(text, name):
    for match in re.finditer(r"\bfunc\s+" + re.escape(name) + r"\s*\(", text):
        end = _balanced_end(text, match.end() - 1)
        if end is None:
            continue
        opening = text.find("{", end)
        if opening < 0:
            continue
        closing = _balanced_end(text, opening)
        if closing is not None:
            yield text[opening + 1:closing - 1], opening + 1


def _ios_indirect_source_matcher(text):
    """Known UIKit helpers and tables whose values actually reach a localization call."""
    positions = {}
    helpers = {
        "MikshatAboutViewController": ("configure", "key"),
        "MikshatSaveShareViewController": ("option", None),
        "MikshatCompassViewController": ("card", None),
        "MikshatSatelliteController": ("showMessage", "key"),
    }
    # This qualified helper owns a strings.txt ID, just like L().
    for arguments, offset in _call_arguments(text, re.compile(r"\bMikshatObservationPresentation\.field\s*\(")):
        positions.update(_literal_key_expression(_first_argument(arguments), offset))
    for name, body, offset in _swift_type_bodies(text):
        if name in helpers:
            helper, argument_label = helpers[name]
            if any(re.search(r"\bL\(key\)", function) for function, _ in _swift_function_bodies(body, helper)):
                for arguments, argument_offset in _call_arguments(body, re.compile(r"\b" + helper + r"\s*\(")):
                    if argument_label:
                        expression, expression_offset = _named_argument(arguments, argument_label)
                    else:
                        expression, expression_offset = _first_argument(arguments), 0
                    positions.update(_literal_key_expression(expression, offset + argument_offset + expression_offset))
        if name == "MikshatOfflineWeatherViewController":
            for function, function_offset in _swift_function_bodies(body, "showError"):
                if re.search(r"\bL\(key\)", function):
                    for match in re.finditer(r'\bkey\s*=\s*"(\w+)"', function):
                        positions[match.group(1)] = offset + function_offset + match.start(1)
        if name == "MikshatOfflineMapsViewController":
            for match in re.finditer(r"\bfor\s+key\s+in\s*\[", body):
                end = _balanced_end(body, match.end() - 1)
                if end is None:
                    continue
                opening = body.find("{", end)
                closing = _balanced_end(body, opening) if opening >= 0 else None
                if closing and re.search(r"\bL\(key\)", body[opening:closing]):
                    for literal in _IOS_LITERAL_RE.finditer(body, match.end(), end - 1):
                        positions[literal.group(1)] = offset + literal.start(1)
        if name == "MikshatToolsViewController" and re.search(r"\bL\(modeKeys\[", body):
            match = re.search(r"\blet\s+modeKeys\s*=\s*\[([^]]*)\]", body)
            if match:
                for literal in _IOS_LITERAL_RE.finditer(match.group(1)):
                    positions[literal.group(1)] = offset + match.start(1) + literal.start(1)
        if name == "MikshatCoordinateInputView":
            for rows in re.finditer(r"\bfor\s*\(\s*degrees,\s*minutes,\s*direction,\s*placeholders,\s*keys\s*\)\s+in\s*\[", body):
                end = _balanced_end(body, rows.end() - 1)
                if end is None:
                    continue
                opening = body.find("{", end)
                closing = _balanced_end(body, opening) if opening >= 0 else None
                if not closing or not re.search(r"\bL\(keys\[index\]\)", body[opening:closing]):
                    continue
                # Only the final key array of these consumed row tuples, not placeholders.
                for match in re.finditer(r',\s*\[([^]]*)\]\s*\)', body[rows.end():end - 1]):
                    for literal in _IOS_LITERAL_RE.finditer(match.group(1)):
                        positions[literal.group(1)] = offset + rows.end() + match.start(1) + literal.start(1)
        if name == "MikshatCompassDial" and re.search(r"\bdirection\.map\s*\{\s*L\(\$0\)", body):
            match = re.search(r"\blet\s+direction\s*=\s*\[([^]]*)\]\[degree\]", body)
            if match:
                for literal in re.finditer(r'\b\d+\s*:\s*"(\w+)"', match.group(1)):
                    positions[literal.group(1)] = offset + match.start(1) + literal.start(1)
    return {key: text.count("\n", 0, position) for key, position in positions.items()}


def _ios_enum_references(sources):
    """Resolve the finite raw-value enums used by the prayer and observation views.

    Both a named model producer and its actual UIKit consumer must be present.
    No catalog prefix or unrelated titleKey/localizationKey property is accepted.
    """
    models = {}
    consumers = []
    for filename, text in sources.items():
        for name, body, offset in _swift_type_bodies(text):
            models[name] = body
            if name in ("MikshatPrayerTimesView", "ObservationCell"):
                consumers.append((filename, text, name, body, offset))
    references = {}
    for filename, text, name, body, offset in consumers:
        for arguments, argument_offset in _call_arguments(body, _IOS_L_CALL_RE):
            expression = arguments.strip()
            model = None
            prefix = None
            extra_values = []
            if name == "MikshatPrayerTimesView":
                if expression in ("prayer.localizationKey", "upcoming.prayer.localizationKey"):
                    model = "MikshatPrayer"
                elif expression in ("method.localizationKey", "choice.localizationKey"):
                    model = "MikshatPrayerMethod"
                declaration = re.search(r'\bvar\s+localizationKey:\s*String\s*\{\s*"(\w+)"\s*\+\s*rawValue\s*\}', models.get(model, ""))
                prefix = declaration.group(1) if declaration else None
            else:
                for candidate, suffix in (
                    ("MikshatObservationDensity", r"\(properties\.density\s*\?\?\s*\.unknown\)\.rawValue"),
                    ("MikshatObservationQuality", r"properties\.quality\.rawValue"),
                    ("MikshatObservationTrend", r"trendKey"),
                ):
                    match = re.fullmatch(r'"(\w+)"\s*\+\s*' + suffix, expression)
                    if match:
                        model, prefix = candidate, match.group(1)
                        break
                if model == "MikshatObservationTrend":
                    trend = re.search(r'\blet\s+trendKey\s*=\s*feature\.kind\s*==\s*\.water\s*&&\s*properties\.trend\s*==\s*\.decreasing\s*\?\s*"(\w+)"\s*:\s*properties\.trend\.rawValue', body)
                    if not trend:
                        continue
                    extra_values.append(trend.group(1))
            if model not in models or prefix is None:
                continue
            values = []
            for case in re.finditer(r"^\s*case\s+([^\n]+)", models[model], re.MULTILINE):
                for value in case.group(1).split(","):
                    match = re.fullmatch(r'\s*(\w+)(?:\s*=\s*"(\w+)")?\s*', value)
                    if match:
                        values.append(match.group(2) or match.group(1))
            line = text.count("\n", 0, offset + argument_offset)
            references.update({prefix + value: SourceReference(filename, line) for value in values + extra_values})
    return references


def _ios_source_matcher(text) -> dict[str, int]:
    references = {}
    for arguments, offset in _call_arguments(text, _IOS_L_CALL_RE):
        references.update({key: text.count("\n", 0, position)
                           for key, position in _literal_key_expression(_first_argument(arguments), offset).items()})
    references.update(_match_references(text, _IOS_NS_RE))
    # Bundle's default table is Localizable; InfoPlist lookups belong to a different target.
    for arguments, offset in _call_arguments(text, re.compile(r"\.localizedString\s*\(")):
        match = re.fullmatch(r'\s*forKey:\s*"(\w+)"\s*,\s*value:\s*nil\s*,\s*table:\s*nil\s*', arguments)
        if match:
            references[match.group(1)] = text.count("\n", 0, offset + match.start(1))
    references.update(_ios_weather_source_matcher(text))
    references.update(_ios_indirect_source_matcher(text))
    return references


def _raise_os_error(error):
    """Fail the scan: a skipped directory would shrink the referenced set instead,
    turning a string that is still in use into a deletion candidate."""
    raise error


# Per source root: (filename extensions, text -> {key: zero-based line} matcher).
_QT_SOURCE_SCANNERS = [((".cpp", ".hpp", ".h", ".mm"), _regex_matcher(_QT_RE))]
_IOS_RESOURCE_SCANNERS = [
    ((".swift", ".m", ".mm", ".h"), _ios_source_matcher),
    ((".xib", ".storyboard"), _xml_matcher(_IOS_XML_RE)),
]
_IOS_INFOPLIST_SCANNERS = [
    ((".plist",), _xml_matcher(_IOS_PLIST_KEY_RE, _IOS_PLIST_TITLE_RE))
]
_SCANNERS = {
    "core": [((".cpp", ".hpp", ".h", ".mm"), _core_source_matcher)],
    "qt": _QT_SOURCE_SCANNERS,
    "android": [
        ((".java", ".kt"), _regex_matcher(_ANDROID_R_RE)),
        ((".xml",), _xml_matcher(_ANDROID_XML_RE)),
    ],
    "ios": _IOS_RESOURCE_SCANNERS + _IOS_INFOPLIST_SCANNERS,
}

# Which source tree each scanner reads.
# Qt references have their own consumer tag and do not require mobile tags.
_ROOTS = (("core", "libs"), ("core", "qt"), ("qt", "qt"), ("android", "android"), ("ios", "iphone"))

# Apple code and resources have unambiguous generated localization targets. Core
# references belong to the Maps app. Chart has no localization lookups or resources,
# so its tag deliberately has no source roots.
_APPLE_TARGETS = ("apple-maps", "apple-chart", "apple-infoplist")
_APPLE_TARGET_ROOTS = (
    ("apple-maps", "iphone/Maps", _IOS_RESOURCE_SCANNERS),
    ("apple-maps", "iphone/CoreApi", _IOS_RESOURCE_SCANNERS),
    ("apple-infoplist", "iphone/Maps", _IOS_INFOPLIST_SCANNERS),
)

# Reference forms whose literal is always a strings.txt key. The scanners above cannot
# answer the opposite question because they deliberately match more than strings.txt:
# Android resources also come from donottranslate.xml and the framework; Info.plist
# usage descriptions can be provided inline without a translation definition.
# Over-matching only keeps a dead string alive, but here it would demand definitions
# for keys that rightly live elsewhere.
_STRICT_SCANNERS = {
    "core": [
        ((".cpp", ".hpp", ".h", ".mm"), _regex_matcher(_CORE_RE)),
        ((".cpp",), _category_source_matcher),
    ],
    "qt": _QT_SOURCE_SCANNERS,
    "ios": _IOS_RESOURCE_SCANNERS
    + [
        ((".plist",), _xml_matcher(_IOS_PLIST_TITLE_RE)),
    ],
}


def scan_referenced_keys(root, scanners) -> dict[str, SourceReference]:
    """Return dictionary {keys: source_reference} for keys referenced under root, excluding generated build trees."""
    references = {}
    ios_sources = {}
    for directory, subdirectories, filenames in os.walk(root, onerror=_raise_os_error):
        subdirectories[:] = [name for name in subdirectories if name != "build"]
        for filename in filenames:
            matchers = [
                matcher
                for extensions, matcher in scanners
                if filename.endswith(extensions)
            ]
            if not matchers:
                continue

            path = os.path.join(directory, filename)
            with open(path, "r", encoding="utf-8") as source:
                text = source.read()
            for matcher in matchers:
                if matcher is _ios_source_matcher:
                    ios_sources[path] = text
                references.update(
                    {key: SourceReference(path, line_number) for key, line_number in matcher(text).items()}
                )
    references.update(_ios_enum_references(ios_sources))
    return references


def scan_all(scanners) -> dict[str, dict[str, SourceReference]]:
    """Return {scanner_name: {key: source_reference}}."""
    referenced = {name: {} for name in scanners}
    for name, relative_root in _ROOTS:
        if name in scanners:
            referenced[name] |= scan_referenced_keys(
                _REPO_ROOT / relative_root, scanners[name]
            )
    return referenced


def scan_apple_targets(core_referenced) -> dict[str, dict[str, SourceReference]]:
    """Return references grouped by the Apple tag that generates their resource."""
    referenced = {tag: {} for tag in _APPLE_TARGETS}
    for tag, relative_root, scanners in _APPLE_TARGET_ROOTS:
        referenced[tag] |= scan_referenced_keys(_REPO_ROOT / relative_root, scanners)
    referenced["apple-maps"] |= core_referenced
    return referenced


def _android_resource_id(kind, name):
    # AAPT exposes an XML name such as type.amenity.atm as R.string.type_amenity_atm.
    return f"{kind}/{name.replace('.', '_')}"


def _android_gradle_resources(text):
    text = _SOURCE_TOKEN_RE.sub(
        lambda match: re.sub(r"[^\n]", " ", match.group(0))
        if match.group(0).startswith(("//", "/*")) else match.group(0), text,
    )
    return {_android_resource_id(match.group(1), match.group(2))
            for match in _ANDROID_GRADLE_RESOURCE_RE.finditer(text)}


def _mask_android_source(text, kotlin=False):
    """Keep code positions while masking comments, character literals and string text.

    Kotlin nests block comments and leaves backslashes literal in raw strings;
    Java text blocks instead honor escaped quotes. The scanner knows the file type.
    """
    masked = list(text)
    position = 0
    while position < len(text):
        start = position
        if text.startswith("//", position):
            end = text.find("\n", position + 2)
            position = len(text) if end < 0 else end
        elif text.startswith("/*", position):
            depth = 1
            position += 2
            while position < len(text) and depth:
                if kotlin and text.startswith("/*", position):
                    depth += 1
                    position += 2
                elif text.startswith("*/", position):
                    depth -= 1
                    position += 2
                else:
                    position += 1
        elif text[position] in "\"'":
            quote = text[position]
            triple = text.startswith('"""', position)
            delimiter = '"""' if triple else quote
            position += len(delimiter)
            while position < len(text):
                if text.startswith(delimiter, position):
                    position += len(delimiter)
                    break
                if text[position] == "\\" and not (kotlin and triple):
                    position += 2
                else:
                    position += 1
        else:
            position += 1
            continue
        for index in range(start, min(position, len(text))):
            if masked[index] != "\n":
                masked[index] = " "
    return "".join(masked)


def _android_resource_matcher(text, xml=False, kotlin=False):
    if xml:
        text = _XML_COMMENT_RE.sub(lambda match: "\n" * match.group(0).count("\n"), text)
        matches = ((match.group(1), match.group(2), match.start(2))
                   for match in _ANDROID_RESOURCE_XML_RE.finditer(text))
    else:
        # Comments and quoted example code do not reference an R field.
        text = _mask_android_source(text, kotlin)
        foreign_r_import = False
        project_aliases = set()
        for imported in re.finditer(
            r"^\s*import\s+([\w.]+)\.R(?:[ \t]+as[ \t]+(\w+))?[ \t]*(?:;|$)", text, re.MULTILINE,
        ):
            namespace, alias = imported.groups()
            owned = namespace == "app.organicmaps" or namespace.startswith("app.organicmaps.")
            if alias and alias != "R":
                if owned:
                    project_aliases.add(alias)
            elif not owned:
                foreign_r_import = True
        matches = [(match.group(2), match.group(3), match.start(3))
                   for match in _ANDROID_RESOURCE_R_RE.finditer(text)
                   if not foreign_r_import or match.group(1)]
        for alias in project_aliases:
            alias_re = re.compile(r"(?<![\w.])" + re.escape(alias) + r"\.(string|plurals)\.(\w+)")
            matches.extend((match.group(1), match.group(2), match.start(2))
                           for match in alias_re.finditer(text))
    return {_android_resource_id(kind, name): text.count("\n", 0, position)
            for kind, name, position in matches}


def scan_android_resource_references(root):
    references = {}
    for directory, subdirectories, filenames in os.walk(root, onerror=_raise_os_error):
        subdirectories[:] = [name for name in subdirectories if name != "build"]
        for filename in filenames:
            if not filename.endswith((".java", ".kt", ".xml")):
                continue
            path = Path(directory) / filename
            text = path.read_text(encoding="utf-8")
            references.update({key: SourceReference(str(path), line)
                               for key, line in _android_resource_matcher(
                                   text, xml=filename.endswith(".xml"), kotlin=filename.endswith(".kt"),
                               ).items()})
    return references


def android_resource_definitions(root, catalog, types_catalog):
    """Use sources of generated resources, so stale generated XML cannot hide a missing ID."""
    definitions = {
        _android_resource_id("plurals" if definition.is_plural() else "string", key)
        for key, definition in catalog.definitions_by_key.items()
        if not definition.tags or any(tag.startswith("android") for tag in definition.tags)
    }
    definitions |= {
        _android_resource_id("plurals" if definition.is_plural() else "string", key)
        for key, definition in types_catalog.definitions_by_key.items()
    }
    # These outputs are declared by tools/unix/generate_localizations.sh. Other
    # strings.xml files (for example wear's app_name) are handwritten and stay in scope.
    generated = {
        root / f"{module}/src/main/res": "strings.xml"
        for module in ("app", "sdk", "libs/car", "libs/downloader", "libs/routing")
    }
    generated[root / "wear/src/main/res"] = "wear_strings.xml"
    for directory, subdirectories, filenames in os.walk(root, onerror=_raise_os_error):
        subdirectories[:] = [name for name in subdirectories if name != "build"]
        folder = Path(directory)
        for filename in filenames:
            path = folder / filename
            if filename.endswith((".gradle", ".gradle.kts")):
                definitions |= _android_gradle_resources(path.read_text(encoding="utf-8"))
            elif filename.endswith(".xml") and folder.name.startswith("values") and folder.parent.name == "res":
                if generated.get(folder.parent) == filename:
                    continue
                if folder.parent == root / "sdk/src/main/res" and filename == "types_strings.xml":
                    continue
                for resource in ET.parse(path).getroot():
                    kind = resource.get("type") if resource.tag == "item" else resource.tag
                    name = resource.get("name")
                    if kind in ("string", "plurals") and name:
                        definitions.add(_android_resource_id(kind, name))
    return definitions


def find_overtagged(tags_by_key, referenced) -> list[str]:
    """Return "key (android)" for every Android tag with no app or core reference."""
    # Core lookups justify Android tags; module ownership is checked by the Android build.
    return sorted(
        f"{key} (android)"
        for key, tags in tags_by_key.items()
        if any(tag.startswith("android") for tag in tags)
        and key not in referenced["android"]
        and key not in referenced["core"]
    )


def find_undertagged(tags_by_key, referenced, core_referenced) -> list[str]:
    """Return "key (android)" for every required Android tag that is absent.

    Such a key is missing from that platform's generated resources, so the lookup
    finds nothing at runtime even though the definition exists. Strict core
    references require Android resources because the core code runs in that app.
    """
    return sorted(
        f"{key} (android)"
        for key in (referenced["android"].keys() | core_referenced.keys()) & tags_by_key.keys()
        if not any(tag.startswith("android") for tag in tags_by_key[key])
    )


def find_overtagged_targets(tags_by_key, referenced_by_tag) -> list[str]:
    """Return "key (tag)" for every exact target tag with no reference."""
    return sorted(
        f"{key} ({tag})"
        for key, tags in tags_by_key.items()
        for tag in tags & referenced_by_tag.keys()
        if key not in referenced_by_tag[tag]
    )


def find_undertagged_targets(tags_by_key, referenced_by_tag):
    """Return "key (tag)" for every exact target reference its tags leave out."""
    return sorted(
        f"{key} ({tag})"
        for tag, referenced in referenced_by_tag.items()
        for key in referenced & tags_by_key.keys()
        if tag not in tags_by_key[key]
    )


def report(problem: str, keys: list[str]) -> int:
    """Print the offending keys, if any, and return the number of failed checks."""
    if not keys:
        return 0
    print(f"Found {len(keys)} translation keys {problem}:")
    print("- ", end="")
    print(*keys, sep="\n- ")
    return 1


def report_references(problem: str, keys: list[str], source_refs: dict[str, SourceReference]) -> int:
    """Print the offending keys with source references, if any, and return the number of failed checks."""
    if not keys:
        return 0
    print(f"Found {len(keys)} translation keys {problem}:")
    for k in keys:
        ref = source_refs[k]
        print(f"- {k} at {ref.filename}:{ref.line_number+1}")
    return 1


def main():
    sys.path.insert(0, str(Path(__file__).resolve().parent / "twine" / "python_twine"))
    try:
        from twine.twine_file import TwineFile
    except ImportError as error:
        sys.exit(
            f"Cannot import Twine. Did you run 'git submodule update --init -- tools/python/twine'? ({error})"
        )

    twine_file = TwineFile()
    twine_file.read(_REPO_ROOT / "data" / "strings" / "strings.txt")
    tags_by_key = {
        key: set(definition.tags or ())
        for key, definition in twine_file.definitions_by_key.items()
    }

    referenced = scan_all(_SCANNERS)
    strict_referenced = scan_all(_STRICT_SCANNERS)
    used = set().union(*referenced.values())
    print(f"Defined: {len(tags_by_key)}, referenced in code: {len(used & set(tags_by_key))}")

    failures = report("no longer used in the codebase", sorted(set(tags_by_key) - used))
    failures += report(
        "tagged for a platform that never references them",
        find_overtagged(tags_by_key, referenced),
    )
    failures += report(
        "referenced by a platform their tags leave out",
        find_undertagged(tags_by_key, referenced, strict_referenced["core"]),
    )
    apple_referenced = scan_apple_targets(strict_referenced["core"])
    failures += report(
        "tagged for an Apple target that never references them",
        find_overtagged_targets(tags_by_key, apple_referenced),
    )
    failures += report(
        "referenced by an Apple target their tags leave out",
        find_undertagged_targets(tags_by_key, apple_referenced),
    )
    qt_referenced = {"qt": strict_referenced["qt"] | strict_referenced["core"]}
    failures += report(
        "tagged for Qt without a Qt reference",
        find_overtagged_targets(tags_by_key, qt_referenced),
    )
    failures += report(
        "referenced by Qt but missing its consumer tag",
        find_undertagged_targets(tags_by_key, qt_referenced),
    )
    strict = strict_referenced["ios"] | strict_referenced["core"] | strict_referenced["qt"]
    failures += report_references(
        "referenced in code but missing from strings.txt",
        sorted(strict.keys() - set(tags_by_key)),
        strict,
    )
    types_catalog = TwineFile()
    types_path = _REPO_ROOT / "data/strings/types_strings.txt"
    if types_path.is_file():
        types_catalog.read(types_path)
    android_references = scan_android_resource_references(_REPO_ROOT / "android")
    android_defined = android_resource_definitions(_REPO_ROOT / "android", twine_file, types_catalog)
    failures += report_references(
        "referenced by Android but missing from its resource sources",
        sorted(android_references.keys() - android_defined),
        android_references,
    )
    if failures:
        return 1
    print("All good. Translation keys and their tags match the code.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
