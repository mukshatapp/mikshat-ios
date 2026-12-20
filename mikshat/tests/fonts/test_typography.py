"""Validate the actual bundled font assets without requiring UIKit or Xcode."""

from pathlib import Path
import hashlib
import struct
import unittest


ROOT = Path(__file__).resolve().parents[3]
FONTS = ROOT / "data" / "fonts"
# Official google/fonts/ofl/zain Git blob identities, verified on download.
OFFICIAL_FONTS = {
    "Zain-ExtraLight.ttf": "92f45babb97747df0b31ed7e2a72ce3832e403e6",
    "Zain-Light.ttf": "6651d7aac6f7bd5f3d16323e8b22c9186f03334c",
    "Zain-Regular.ttf": "55347d6e3792aeb06a8620894d0c8d5e7389498b",
    "Zain-ExtraBold.ttf": "ac980c2aca4ca7cd263ac4544df10e88820d4e87",
    "Zain-Black.ttf": "146da0c5f6a7d3b74ae1562e392ce82293a8254b",
}
FACES = {**{name: name.removesuffix(".ttf") for name in OFFICIAL_FONTS},
         "00_NotoNaskhArabic-Regular.ttf": "Zain-Bold"}


class Font:
    def __init__(self, path):
        self.data = path.read_bytes()
        count = self.u16(4)
        self.tables = {}
        for index in range(count):
            tag, _, offset, length = struct.unpack_from(">4sIII", self.data, 12 + index * 16)
            self.tables[tag] = (offset, length)

    def u16(self, offset):
        return struct.unpack_from(">H", self.data, offset)[0]

    def u32(self, offset):
        return struct.unpack_from(">I", self.data, offset)[0]

    def names(self, name_id):
        offset, _ = self.tables[b"name"]
        count, strings_offset = self.u16(offset + 2), self.u16(offset + 4)
        result = set()
        for index in range(count):
            platform, _, _, identifier, length, value_offset = struct.unpack_from(
                ">HHHHHH", self.data, offset + 6 + index * 12)
            if identifier == name_id:
                value = self.data[offset + strings_offset + value_offset:
                                  offset + strings_offset + value_offset + length]
                result.add(value.decode("utf-16-be" if platform in (0, 3) else "mac_roman"))
        return result

    def has_glyph(self, character):
        codepoint = ord(character)
        cmap, _ = self.tables[b"cmap"]
        for index in range(self.u16(cmap + 2)):
            platform, encoding, relative = struct.unpack_from(">HHI", self.data, cmap + 4 + index * 8)
            if platform != 0 and (platform != 3 or encoding not in (1, 10)):
                continue
            offset = cmap + relative
            format_number = self.u16(offset)
            if format_number == 12:
                for group in range(self.u32(offset + 12)):
                    start, end, glyph = struct.unpack_from(">III", self.data, offset + 16 + group * 12)
                    if start <= codepoint <= end and glyph + codepoint - start:
                        return True
            elif format_number == 4 and codepoint <= 0xFFFF:
                count = self.u16(offset + 6) // 2
                for segment in range(count):
                    end = self.u16(offset + 14 + segment * 2)
                    start = self.u16(offset + 16 + count * 2 + segment * 2)
                    if not start <= codepoint <= end:
                        continue
                    delta = struct.unpack_from(">h", self.data, offset + 16 + count * 4 + segment * 2)[0]
                    range_address = offset + 16 + count * 6 + segment * 2
                    relative_glyph = self.u16(range_address)
                    glyph = ((codepoint + delta) & 0xFFFF) if not relative_glyph else self.u16(
                        range_address + relative_glyph + (codepoint - start) * 2)
                    if relative_glyph and glyph:
                        glyph = (glyph + delta) & 0xFFFF
                    if glyph:
                        return True
        return False

    def substitution_features(self):
        offset, _ = self.tables[b"GSUB"]
        feature_list = offset + self.u16(offset + 6)
        return {self.data[feature_list + 2 + index * 6:feature_list + 6 + index * 6]
                for index in range(self.u16(feature_list))}


class TypographyResourceTests(unittest.TestCase):
    def test_downloaded_faces_match_the_official_assets(self):
        for name, expected in OFFICIAL_FONTS.items():
            with self.subTest(font=name):
                data = (FONTS / name).read_bytes()
                actual = hashlib.sha1(b"blob " + str(len(data)).encode() + b"\0" + data).hexdigest()
                self.assertEqual(actual, expected)

    def test_every_face_has_the_zain_family_and_expected_postscript_name(self):
        for name, expected in FACES.items():
            with self.subTest(font=name):
                font = Font(FONTS / name)
                self.assertEqual(font.names(16) or font.names(1), {"Zain"})
                self.assertEqual(font.names(6), {expected})

    def test_arabic_latin_and_both_digit_sets_are_covered(self):
        text = "مكشات Mikshat 0123456789 ٠١٢٣٤٥٦٧٨٩"
        for name in FACES:
            font = Font(FONTS / name)
            for character in set(text):
                with self.subTest(font=name, character=character):
                    self.assertTrue(font.has_glyph(character))

    def test_numeric_faces_support_real_tabular_digits(self):
        for name in FACES:
            with self.subTest(font=name):
                self.assertIn(b"tnum", Font(FONTS / name).substitution_features())

    def test_added_faces_keep_their_open_font_license_and_notices(self):
        license_text = (FONTS / "OFL-Zain.txt").read_text()
        self.assertIn("The Zain Project Authors", license_text)
        self.assertIn("SIL OPEN FONT LICENSE Version 1.1", license_text)
        notices = (FONTS / "FONT-NOTICES.txt").read_text()
        for name in OFFICIAL_FONTS:
            self.assertIn(name, notices)


if __name__ == "__main__":
    unittest.main()
