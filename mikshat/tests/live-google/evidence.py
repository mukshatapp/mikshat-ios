"""Bounded screenshot comparison for the opt-in live renderer verification.

These checks establish a textured map-region change and reversal at a camera
position verified separately. They do not identify an imagery vendor or prove
physical-device behavior. Provider attribution and native state are separate gates.
"""

import math
from pathlib import Path
import struct
import zlib


MAX_BYTES = 16 * 1024 * 1024
MAX_PIXELS = 4_000_000
SCOPE = "Fixed-camera simulator pixel change/reversal; not vendor or physical-device proof"


class PNGError(ValueError):
    pass


def _paeth(left, up, upper_left):
    value = left + up - upper_left
    a, b, c = abs(value - left), abs(value - up), abs(value - upper_left)
    return left if a <= b and a <= c else up if b <= c else upper_left


def _decode(path):
    path = Path(path)
    if not path.is_file() or path.stat().st_size > MAX_BYTES:
        raise PNGError("Screenshot is absent or exceeds the file limit")
    with path.open("rb") as stream:
        encoded = stream.read(MAX_BYTES + 1)
    if len(encoded) > MAX_BYTES or encoded[:8] != b"\x89PNG\r\n\x1a\n":
        raise PNGError("Screenshot is not a bounded PNG")
    offset, size, channels = 8, None, None
    compressed, idat_seen, idat_ended, palette_seen, ended = bytearray(), False, False, False, False
    while offset < len(encoded):
        if offset + 12 > len(encoded):
            raise PNGError("Truncated PNG chunk")
        length = struct.unpack_from(">I", encoded, offset)[0]
        kind = encoded[offset + 4:offset + 8]
        end = offset + length + 12
        if end > len(encoded):
            raise PNGError("Truncated PNG chunk")
        if not all(65 <= c <= 90 or 97 <= c <= 122 for c in kind) or kind[2] & 32:
            raise PNGError("Invalid PNG chunk type")
        value = encoded[offset + 8:end - 4]
        if zlib.crc32(kind + value) & 0xFFFFFFFF != struct.unpack_from(">I", encoded, end - 4)[0]:
            raise PNGError("PNG checksum mismatch")
        if size is None and kind != b"IHDR":
            raise PNGError("PNG must begin with its image header")
        if kind == b"IHDR":
            if size is not None or length != 13:
                raise PNGError("Invalid PNG image header")
            width, height, depth, color, compression, filtering, interlace = struct.unpack(">IIBBBBB", value)
            if not (20 <= width <= 4096 and 20 <= height <= 4096 and width * height <= MAX_PIXELS):
                raise PNGError("Screenshot dimensions exceed the pixel limits")
            if depth != 8 or color not in (2, 6) or (compression, filtering, interlace) != (0, 0, 0):
                raise PNGError("Only noninterlaced 8-bit RGB/RGBA screenshots are supported")
            size, channels = (width, height), 3 if color == 2 else 4
        elif kind == b"IDAT":
            if idat_ended:
                raise PNGError("PNG image chunks must be contiguous")
            idat_seen = True
            compressed.extend(value)
        elif kind == b"IEND":
            if length or not idat_seen or end != len(encoded):
                raise PNGError("Invalid PNG end marker")
            ended = True
            break
        elif kind == b"PLTE":
            if palette_seen or idat_seen or not 0 < length <= 768 or length % 3:
                raise PNGError("Invalid PNG suggested palette")
            palette_seen = True
        else:
            if idat_seen:
                idat_ended = True
            if not kind[0] & 32:
                raise PNGError("Unsupported critical PNG chunk")
        offset = end
    if not ended:
        raise PNGError("PNG end marker is missing")
    width, height = size
    stride = width * channels
    expected = height * (stride + 1)
    try:
        inflater = zlib.decompressobj()
        raw = inflater.decompress(compressed, expected + 1)
        if len(raw) != expected or not inflater.eof or inflater.unused_data or inflater.unconsumed_tail:
            raise PNGError("PNG image stream does not match its bounded dimensions")
    except zlib.error:
        raise PNGError("Invalid PNG compressed image stream") from None
    # This fixed central region excludes the status bar, layer controls and credits.
    x0, x1, y0, y1 = width // 5, 4 * width // 5, 3 * height // 10, 7 * height // 10
    crop = bytearray()
    previous = bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        filter_type, row = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        if filter_type > 4:
            raise PNGError("Unsupported PNG scanline filter")
        if filter_type:
            for i, value in enumerate(row):
                left = row[i - channels] if i >= channels else 0
                up = previous[i]
                upper_left = previous[i - channels] if i >= channels else 0
                prediction = (left if filter_type == 1 else up if filter_type == 2 else
                              (left + up) // 2 if filter_type == 3 else _paeth(left, up, upper_left))
                row[i] = (value + prediction) & 255
        if channels == 4 and any(row[i] != 255 for i in range(3, stride, 4)):
            raise PNGError("Screenshot pixels must be opaque")
        if y0 <= y < y1:
            if channels == 3:
                crop.extend(row[x0 * 3:x1 * 3])
            else:
                for x in range(x0, x1):
                    crop.extend(row[x * 4:x * 4 + 3])
        previous = row
    return size, bytes(crop)


def _difference(first, second):
    changed = total = 0
    for i in range(0, len(first), 3):
        difference = sum(abs(first[i + c] - second[i + c]) for c in range(3))
        total += difference
        changed += difference >= 75  # Mean absolute RGB distance >= 25/255.
    pixels = len(first) // 3
    return {"changedFraction": changed / pixels, "meanAbsoluteDelta": total / (pixels * 3)}


def _texture(pixels):
    count = len(pixels) // 3
    minimum, maximum, total, squares = 255, 0, 0, 0
    colors = set()
    for i in range(0, len(pixels), 3):
        red, green, blue = pixels[i:i + 3]
        value = (77 * red + 150 * green + 29 * blue) >> 8
        minimum, maximum = min(minimum, value), max(maximum, value)
        total += value
        squares += value * value
        colors.add((red // 32, green // 32, blue // 32))
    return {"luminanceRange": maximum - minimum,
            "luminanceStdDev": math.sqrt(max(0, squares / count - (total / count) ** 2)),
            "quantizedColors": len(colors)}


def verify_triplet(before, enabled, disabled):
    result = {"passed": False, "reasons": [], "scope": SCOPE,
              "normalizedCrop": [0.2, 0.3, 0.8, 0.7]}
    try:
        images = [_decode(path) for path in (before, enabled, disabled)]
        if not images[0][0] == images[1][0] == images[2][0]:
            raise PNGError("Screenshot dimensions differ between phases")
        result["width"], result["height"] = images[0][0]
        result["cropPixels"] = len(images[0][1]) // 3
        on = result["enabledVsBefore"] = _difference(images[0][1], images[1][1])
        off = result["disabledVsBefore"] = _difference(images[0][1], images[2][1])
        texture = result["enabledTexture"] = _texture(images[1][1])
        if on["changedFraction"] < 0.20:
            result["reasons"].append("Enabled map region did not change meaningfully")
        if off["changedFraction"] > 0.08 or off["meanAbsoluteDelta"] > 8:
            result["reasons"].append("Disabling imagery did not restore the baseline map region")
        if texture["luminanceRange"] < 32 or texture["luminanceStdDev"] < 8 or texture["quantizedColors"] < 12:
            result["reasons"].append("Enabled map region lacks image texture")
        result["passed"] = not result["reasons"]
    except (PNGError, OSError):
        # No path, file contents or exception details enter exported evidence.
        result["reasons"].append("Missing, malformed, unsupported or oversized screenshot evidence")
    return result
