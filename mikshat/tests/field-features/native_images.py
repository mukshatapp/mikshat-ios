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
    allowed_points = ((390, 844), (844, 390))
    if metadata.get("captureScope") == "attached-map-scene":
        # The runner uses iPhone 16 and an installed 13-inch iPad, without
        # resizing their real app windows to the component-fixture dimensions.
        sizes = {"phone": ((393, 852), (852, 393)),
                 "tablet": ((1024, 1366), (1366, 1024), (1032, 1376), (1376, 1032))}
        allowed_points = sizes.get(metadata.get("deviceFamily"), ())
        if points != (metadata.get("windowWidth"), metadata.get("windowHeight")):
            raise ValueError("Scene capture must preserve its actual window dimensions")
    if points not in allowed_points or type(scale) not in (int, float) or scale not in (1, 2, 3):
        raise ValueError("Unsupported UIKit dimensions or scale")
    pixels = struct.unpack(">II", body[16:24])
    expected = int(points[0] * scale), int(points[1] * scale)
    if pixels != expected or pixels != (metadata.get("pixelWidth"), metadata.get("pixelHeight")):
        raise ValueError("PNG pixels do not match UIKit dimensions")
    return dict(metadata, bytes=len(body))
