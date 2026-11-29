from pathlib import Path
import base64
import json
import shutil
import struct
import subprocess
import sys


VIEWPORTS = (
    "compact-phone-portrait", "compact-phone-landscape", "light-portrait", "dark-portrait",
    "light-landscape", "dark-landscape", "large-phone-portrait", "ipad-portrait", "ipad-landscape",
)
EXPECTED_IMAGES = frozenset(
    {f"weather-{name}{stage}-fixture.png" for name in VIEWPORTS
     for stage in ("", "-forecast", "-last-hour", "-rotated")}
    | {f"weather-large-type-{name}-{orientation}{stage}-fixture.png"
       for name in ("small-phone", "large-phone", "ipad") for orientation in ("portrait", "landscape")
       for stage in ("", "-forecast")}
    | {"weather-saved-after-failed-refresh-fixture.png", "weather-no-saved-selected-site-fixture.png",
       "weather-partial-forecast-fixture.png"}
)


def has_png_header(path):
    with path.open("rb") as image:
        header = image.read(33)
    return (len(header) == 33 and header[:8] == b"\x89PNG\r\n\x1a\n" and header[12:16] == b"IHDR"
            and all(struct.unpack(">II", header[16:24])))


def image_manifest(directory):
    names = {image.name for image in directory.glob("weather-*-fixture.png") if image.is_file()}
    invalid = sorted(name for name in names if not has_png_header(directory / name))
    return {"nativeWeatherImages": len(names), "names": sorted(names),
            "missing": sorted(EXPECTED_IMAGES - names), "unexpected": sorted(names - EXPECTED_IMAGES),
            "invalid": invalid, "passed": names == EXPECTED_IMAGES and not invalid,
            "data": "synthetic injected forecasts", "renderer": "actual UIKit views"}


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: collect-native-images.py SIMULATOR_UDID OUTPUT_DIRECTORY")
    udid, output = sys.argv[1:]
    target = Path(output)
    target.mkdir(parents=True, exist_ok=True)
    container = subprocess.check_output(["xcrun", "simctl", "get_app_container", udid,
                                          "com.mikshat.maps.debug", "data"], text=True).strip()
    source = Path(container) / "Documents"
    report = image_manifest(source)
    # Do not let a previous collection leave stale fixture PNGs in the uploaded artifact.
    for image in target.glob("weather-*-fixture.png"):
        if image.is_file():
            image.unlink()
    for name in report["names"]:
        shutil.copy2(source / name, target / name)
    print(json.dumps(report))
    if not report["passed"]:
        raise SystemExit("Expected 51 valid named weather fixture PNGs; see missing/unexpected/invalid names")
    for name in ["weather-light-portrait-fixture.png", "weather-dark-landscape-last-hour-fixture.png"]:
        path = target / name
        preview = target / ("preview-" + name)
        subprocess.run(["sips", "-Z", "700", str(path), "--out", str(preview)], check=True,
                       stdout=subprocess.DEVNULL)
        data = preview.read_bytes()
        if len(data) <= 300_000:
            print("MIKSHAT_WEATHER_PREVIEW " + json.dumps({"name": preview.name,
                  "pngBase64": base64.b64encode(data).decode("ascii")}))


if __name__ == "__main__":
    main()
