"""Collect actual production UIKit component captures from the app-hosted tests.

These PNGs verify the speed card and direct-guidance information view. They are
not screenshots of a connected CarPlay display or its system-owned templates.
"""

import argparse
import base64
import json
from pathlib import Path
import shutil
import struct
import subprocess
import zlib


# Exact 2x metric fixtures: the production width reserves three Zain digits,
# the localized km/h label and 28 points of spacing. Arabic needs a wider card.
SPEED_SIZES = {
    "ar": {"main": (340, 128), "compact": (298, 112)},
    "en": {"main": (312, 128), "compact": (274, 112)},
}
FIXED_SIZES = {
    **{f"direct-trip-{size}-{style}-{value}.png": dimensions
       for size, dimensions in (("main", (528, 112)), ("compact", (464, 112)))
       for style in ("light", "dark") for value in ("moving", "waiting")},
    **{f"bottom-layout-{size}-{style}-information.png": dimensions
       for size, dimensions in (("main", (1600, 960)), ("compact", (720, 432)))
       for style in ("light", "dark")},
}
EXPECTED_IMAGES = frozenset(FIXED_SIZES) | {
    f"speed-{size}-{style}-{value}.png"
    for size in ("main", "compact") for style in ("light", "dark")
    for value in ("zero", "three-digits", "unknown")
}
SCOPE = "Actual production UIKit component renders; not a connected CarPlay display or native template assertion"
MANIFEST_PREFIX = "MIKSHAT_CARPLAY_IMAGE_MANIFEST "
PREVIEW_PREFIX = "MIKSHAT_CARPLAY_PREVIEW "
PREVIEW_NAMES = ("speed-main-light-three-digits.png", "direct-trip-main-dark-moving.png")
MAXIMUM_PREVIEW_BASE64_BYTES = 200_000
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def expected_sizes(language):
    if language not in SPEED_SIZES:
        raise ValueError("Unsupported CarPlay capture language: " + str(language))
    return {**FIXED_SIZES,
            **{f"speed-{size}-{style}-{value}.png": dimensions
               for size, dimensions in SPEED_SIZES[language].items()
               for style in ("light", "dark") for value in ("zero", "three-digits", "unknown")}}


def _paeth(left, above, upper_left):
    prediction = left + above - upper_left
    distances = (abs(prediction - left), abs(prediction - above), abs(prediction - upper_left))
    return (left, above, upper_left)[distances.index(min(distances))]


def inspect_png(path):
    """Decode ordinary UIKit RGB/gray PNG scanlines without third-party modules."""
    data = path.read_bytes()
    if data[:8] != PNG_SIGNATURE:
        raise ValueError("Missing PNG signature")
    position = 8
    header = None
    compressed = bytearray()
    finished = False
    while position < len(data):
        if position + 12 > len(data):
            raise ValueError("Truncated PNG chunk")
        length = struct.unpack_from(">I", data, position)[0]
        kind = data[position + 4:position + 8]
        end = position + 12 + length
        if end > len(data):
            raise ValueError("Truncated PNG payload")
        payload = data[position + 8:position + 8 + length]
        checksum = struct.unpack_from(">I", data, position + 8 + length)[0]
        if zlib.crc32(kind + payload) & 0xffffffff != checksum:
            raise ValueError("Invalid PNG checksum")
        if header is None and kind != b"IHDR":
            raise ValueError("Missing initial PNG header")
        if kind == b"IHDR":
            if header is not None or length != 13:
                raise ValueError("Invalid PNG header")
            header = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IDAT":
            compressed.extend(payload)
        elif kind == b"IEND":
            if length or end != len(data):
                raise ValueError("Invalid PNG ending")
            finished = True
            break
        position = end
    if not finished or header is None or not compressed:
        raise ValueError("Incomplete PNG image")
    width, height, depth, color, compression, filtering, interlace = header
    if not width or not height or depth not in (8, 16) or color not in (0, 2, 4, 6):
        raise ValueError("Unsupported UIKit PNG dimensions or color encoding")
    if compression or filtering or interlace:
        raise ValueError("Unsupported UIKit PNG compression or interlace")
    channels = {0: 1, 2: 3, 4: 2, 6: 4}[color]
    pixel_bytes = channels * depth // 8
    stride = width * pixel_bytes
    decoder = zlib.decompressobj()
    try:
        pixels = decoder.decompress(compressed) + decoder.flush()
    except zlib.error as error:
        raise ValueError("Invalid PNG pixel stream") from error
    if not decoder.eof or decoder.unused_data or len(pixels) != height * (stride + 1):
        raise ValueError("Incomplete PNG pixel stream")
    previous = bytes(stride)
    colors = set()
    for index in range(height):
        offset = index * (stride + 1)
        filter_type = pixels[offset]
        if filter_type > 4:
            raise ValueError("Invalid PNG row filter")
        row = bytearray(pixels[offset + 1:offset + 1 + stride])
        if filter_type:
            for column in range(stride):
                left = row[column - pixel_bytes] if column >= pixel_bytes else 0
                above = previous[column]
                upper_left = previous[column - pixel_bytes] if column >= pixel_bytes else 0
                if filter_type == 1:
                    adjustment = left
                elif filter_type == 2:
                    adjustment = above
                elif filter_type == 3:
                    adjustment = (left + above) // 2
                else:
                    adjustment = _paeth(left, above, upper_left)
                row[column] = (row[column] + adjustment) & 255
        if len(colors) < 2:
            for column in range(0, stride, pixel_bytes):
                pixel = bytes(row[column:column + pixel_bytes])
                if color in (4, 6) and not any(pixel[-(depth // 8):]):
                    continue
                colors.add(pixel)
                if len(colors) == 2:
                    break
        previous = row
    return {"width": width, "height": height, "nonBlank": len(colors) > 1}


def image_manifest(directory, language):
    sizes = expected_sizes(language)
    directory = Path(directory)
    names = {path.name for path in directory.glob("*.png") if path.is_file()}
    invalid = []
    errors = {}
    dimensions = {}
    for name in sorted(names):
        try:
            image = inspect_png(directory / name)
            dimensions[name] = [image["width"], image["height"]]
            if name in sizes and tuple(dimensions[name]) != sizes[name]:
                raise ValueError("PNG dimensions do not match the tested production component")
            if not image["nonBlank"]:
                raise ValueError("Blank or completely transparent component capture")
        except (OSError, ValueError) as error:
            invalid.append(name)
            errors[name] = str(error)
    return {"nativeCarPlayComponentImages": len(names), "language": language, "names": sorted(names),
            "missing": sorted(EXPECTED_IMAGES - names), "unexpected": sorted(names - EXPECTED_IMAGES),
            "invalid": invalid, "errors": errors, "dimensions": dimensions,
            "passed": names == EXPECTED_IMAGES and not invalid,
            "scope": SCOPE, "data": "Synthetic speed and trip metric fixtures", "renderer": "Actual UIKit views"}


def emit_previews(target):
    reports = []
    for name in PREVIEW_NAMES:
        preview = target / ("preview-" + name)
        subprocess.run(["sips", "-Z", "600", str(target / name), "--out", str(preview)],
                       check=True, stdout=subprocess.DEVNULL)
        data = preview.read_bytes()
        encoded = base64.b64encode(data).decode("ascii")
        if len(encoded) > MAXIMUM_PREVIEW_BASE64_BYTES:
            raise ValueError("CarPlay UIKit component preview exceeds the byte limit")
        reports.append({"name": preview.name, "pngBase64": encoded,
                        "scope": SCOPE})
    for report in reports:
        print(PREVIEW_PREFIX + json.dumps(report))


def collect(udid, output, language):
    expected_sizes(language)
    target = Path(output)
    target.mkdir(parents=True, exist_ok=True)
    container = subprocess.check_output(["xcrun", "simctl", "get_app_container", udid,
                                         "com.mikshat.maps.debug", "data"], text=True).strip()
    source = Path(container) / "Documents/MikshatCarPlayTestImages"
    if source.resolve() == target.resolve():
        raise ValueError("The capture destination must be separate from the simulator source")
    report = image_manifest(source, language)
    # This is a dedicated component artifact directory, never the weather directory.
    for image in target.glob("*.png"):
        if image.is_file():
            image.unlink()
    for name in report["names"]:
        shutil.copy2(source / name, target / name)
    (target / "manifest.json").write_text(json.dumps(report, indent=2) + "\n")
    print(MANIFEST_PREFIX + json.dumps(report))
    if not report["passed"]:
        raise ValueError(f"Expected exactly {len(EXPECTED_IMAGES)} valid, nonblank, named CarPlay UIKit component PNGs")
    emit_previews(target)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator_udid")
    parser.add_argument("output_directory", type=Path,
                        help="Dedicated directory for the required component PNGs and their manifest")
    parser.add_argument("--language", choices=("ar", "en"), required=True)
    options = parser.parse_args()
    try:
        collect(options.simulator_udid, options.output_directory, options.language)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit(str(error)) from error


if __name__ == "__main__":
    main()
