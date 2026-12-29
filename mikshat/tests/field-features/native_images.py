"""Check native point sizes against the actual UIKit image scale and PNG pixels."""

import json
import struct


def inspect(path, language):
    body = path.read_bytes()
    if len(body) < 5000 or body[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("Missing or empty native PNG")
    metadata = json.loads(path.with_name(path.name + ".json").read_text())
    if (metadata.get("schema") != "mikshat-field-uikit-capture-v2"
            or metadata.get("file") != path.name or metadata.get("language") != language):
        raise ValueError("Capture identity mismatch")
    appearance = "dark" if path.stem.endswith("-dark") else "light" if path.stem.endswith("-light") else None
    if appearance is None or metadata.get("interfaceStyle") != appearance:
        raise ValueError("Capture appearance mismatch")
    points = metadata.get("pointWidth"), metadata.get("pointHeight")
    scale = metadata.get("scale")
    if points not in ((390, 844), (844, 390)) or type(scale) not in (int, float) or scale not in (1, 2, 3):
        raise ValueError("Unsupported UIKit dimensions or scale")
    pixels = struct.unpack(">II", body[16:24])
    expected = int(points[0] * scale), int(points[1] * scale)
    if pixels != expected or pixels != (metadata.get("pixelWidth"), metadata.get("pixelHeight")):
        raise ValueError("PNG pixels do not match UIKit dimensions")
    return dict(metadata, bytes=len(body))
