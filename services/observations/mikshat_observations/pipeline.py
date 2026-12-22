"""Seasonal anomaly/temporary optical water processing on real rasters."""

from datetime import timedelta
import json
import math
import os
from pathlib import Path
import tempfile
import uuid

import numpy as np
from pyproj import Transformer
from rasterio.features import geometry_mask, shapes
from shapely.geometry import mapping, shape
from shapely.ops import transform

from .cdse import CDSE, Grid
from .common import (
    MAX_BYTES,
    MAX_FEATURES,
    MAX_VERTICES,
    Unavailable,
    check_geometry_limits,
    iso,
    load_geometry,
    now,
    parts,
    read_json,
    region,
    surface_area,
    utc,
    vertex_count,
)
from .masks import EXCLUSIONS, MaskBundle, local_file


DEFAULT_THRESHOLDS = {
    "minimumNDVI": 0.3,
    "minimumNDVIAnomaly": 0.15,
    "minimumMNDWI": 0.0,
    "maximumWaterNDVI": 0.2,
    "maximumBaselineWaterFrequency": 0.0,
    "minimumAreaSquareMeters": 1600,
    "minimumClearFraction": 0.8,
    "maximumTileCloudPercent": 20,
    "qualityBufferPixels": 2,
    "seasonWindowDays": 30,
}


class Profile:
    def __init__(self, value, path, aoi, generated_at):
        self.value = value
        self.version = value.get("version", "experimental-optical-v1")
        self.quality = "low"
        if value.get("schemaVersion") != 1 or not isinstance(self.version, str) or not 0 < len(self.version) <= 80:
            raise Unavailable("A versioned detector profile is required")
        validation = value.get("validation", {})
        if validation:
            # Calibration evidence applies to a geographic scope, never to all Saudi Arabia by assertion.
            for key in ("reportURL", "referenceDataset", "method", "limitations"):
                if not isinstance(validation.get(key), str) or not validation[key].strip():
                    raise Unavailable("Detector validation evidence missing: " + key)
            if not validation["reportURL"].startswith("https://"):
                raise Unavailable("Detector validation report requires an HTTPS reference")
            if not utc(validation["validatedAt"]) <= generated_at <= utc(validation["validUntil"]):
                raise Unavailable("Detector validation is expired or future dated")
            for metric in ("springPrecision", "waterPrecision"):
                number = validation.get(metric)
                if isinstance(number, bool) or not isinstance(number, (float, int)) or not 0 < number <= 1:
                    raise Unavailable("Measured detector validation precision is required: " + metric)
            coverage = load_geometry(local_file(Path(path).parent, value["coverage"]))
            if not coverage.covers(aoi):
                raise Unavailable("AOI is outside the detector's validated coverage")
            # A report can retain low quality; no default threshold result is promoted automatically.
            self.quality = validation.get("quality", "low")
            if self.quality not in ("low", "moderate"):
                raise Unavailable("Validated estimate quality must be low or moderate")
        bounds = {
            "minimumNDVI": (-1, 1),
            "minimumNDVIAnomaly": (0, 2),
            "minimumMNDWI": (-1, 1),
            "maximumWaterNDVI": (-1, 1),
            "maximumBaselineWaterFrequency": (0, 1),
            "minimumAreaSquareMeters": (400, 100000000),
            "minimumClearFraction": (0.5, 1),
            "maximumTileCloudPercent": (0, 30),
            "qualityBufferPixels": (1, 5),
            "seasonWindowDays": (1, 30),
        }
        self.thresholds = {**DEFAULT_THRESHOLDS, **value.get("thresholds", {})}
        self.value = {**value, "version": self.version, "thresholds": self.thresholds, "quality": self.quality}
        for key, (low, high) in bounds.items():
            number = self.thresholds.get(key)
            if (
                isinstance(number, bool)
                or not isinstance(number, (int, float))
                or not math.isfinite(number)
                or not low <= number <= high
            ):
                raise Unavailable("Missing/out-of-range calibrated threshold: " + key)
        for key in ("qualityBufferPixels", "seasonWindowDays"):
            if int(self.thresholds[key]) != self.thresholds[key]:
                raise Unavailable("Threshold must be an integer: " + key)


def clear_pixels(bands, radius):
    """Exclude invalid SCL, shadow, snow, cloud, saturation and adjacent pixels."""
    good = np.isfinite(bands).all(axis=0) & (bands[5] == 1) & np.isin(bands[4], [4, 5, 6])
    good &= (bands[:4] >= 0).all(axis=0) & (bands[:4] <= 1.5).all(axis=0)
    radius = int(radius)
    padded = np.pad(good, radius, constant_values=False)
    screened = np.ones_like(good)
    for y in range(radius * 2 + 1):
        for x in range(radius * 2 + 1):
            screened &= padded[y : y + good.shape[0], x : x + good.shape[1]]
    return screened


def index(a, b):
    denominator = a + b
    return np.divide(a - b, denominator, out=np.full_like(a, np.nan), where=denominator > 1e-8)


def classify(current, baselines, grid, masks, profile):
    t = profile.thresholds
    all_bands = [current, *baselines]
    valid = [clear_pixels(bands, t["qualityBufferPixels"]) for bands in all_bands]
    project = Transformer.from_crs("EPSG:4326", grid.crs, always_xy=True).transform
    scope = geometry_mask(
        [mapping(transform(project, masks.scope))], out_shape=valid[0].shape, transform=grid.transform, invert=True
    )
    if not scope.any():
        raise Unavailable("Saudi AOI contains no 20 m pixels")
    clear = np.logical_and.reduce(valid)
    ndvi = [index(b[2], b[1]) for b in all_bands]
    mndwi = [index(b[0], b[3]) for b in all_bands]
    finite = np.logical_and.reduce([np.isfinite(v) for v in [*ndvi, *mndwi]])
    clear &= finite & scope
    if np.count_nonzero(clear) / np.count_nonzero(scope) < t["minimumClearFraction"]:
        raise Unavailable("Insufficient comparable clear pixels across current and seasonal baseline scenes")
    baseline_ndvi = np.median(np.stack(ndvi[1:]), axis=0)
    baseline_water = np.mean(np.stack([v >= t["minimumMNDWI"] for v in mndwi[1:]]), axis=0)
    water = (
        clear
        & (mndwi[0] >= t["minimumMNDWI"])
        & (ndvi[0] <= t["maximumWaterNDVI"])
        & (baseline_water <= t["maximumBaselineWaterFrequency"])
    )
    spring = clear & ~water & (ndvi[0] >= t["minimumNDVI"]) & ((ndvi[0] - baseline_ndvi) >= t["minimumNDVIAnomaly"])
    return {"spring": spring, "water": water}, float(np.count_nonzero(clear) / np.count_nonzero(scope))


def vectorize(detected, grid, masks, profile, observed_at, kinds):
    unproject = Transformer.from_crs(grid.crs, "EPSG:4326", always_xy=True).transform
    features = []
    for kind in sorted(kinds):
        selected = detected[kind]
        for geometry, value in shapes(
            selected.astype("uint8"), mask=selected, transform=grid.transform, connectivity=4
        ):
            if value != 1:
                continue
            # Apply every actual exclusion polygon before assigning natural/eligible status.
            clipped = masks.clip(transform(unproject, shape(geometry)))
            for part in parts(clipped):
                area = surface_area(part)
                if area < profile.thresholds["minimumAreaSquareMeters"]:
                    continue
                check_geometry_limits(part)
                point = part.representative_point()
                # Deterministic content identity; time remains explicit and never relabelled as current.
                identifier = str(uuid.uuid5(uuid.NAMESPACE_URL, kind + iso(observed_at) + part.wkb_hex))
                features.append(
                    {
                        "type": "Feature",
                        "id": identifier,
                        "geometry": mapping(part),
                        "properties": {
                            "kind": kind,
                            "name": (
                                "Estimated seasonal vegetation" if kind == "spring" else "Estimated temporary water"
                            ),
                            "countryCode": "SA",
                            "observedAt": iso(observed_at),
                            "areaSquareMeters": area,
                            "density": "unknown",
                            "trend": "unknown",
                            "quality": profile.quality,
                            "landUse": "natural",
                            "referenceCoordinate": {"latitude": point.y, "longitude": point.x},
                        },
                    }
                )
                if len(features) > MAX_FEATURES:
                    raise Unavailable("Feature limit exceeded; subdivide the AOI")
    if sum(vertex_count(shape(f["geometry"])) for f in features) > MAX_VERTICES:
        raise Unavailable("Vertex limit exceeded; subdivide the AOI")
    return features


def run(job, client=None, generated_at=None):
    generated_at = generated_at or now()
    aoi = region(job["bbox"], 100)
    kinds = set(job.get("kinds", ["spring", "water"]))
    if not kinds or not kinds <= {"spring", "water"}:
        raise Unavailable("kinds must contain spring and/or water")
    mask_path, profile_path = job.get("masks"), job.get("profile")
    if not mask_path:
        raise Unavailable("Job requires a complete mask bundle path")
    masks = MaskBundle(read_json(mask_path), mask_path, aoi, generated_at)
    profile = Profile(
        read_json(profile_path) if profile_path else {"schemaVersion": 1}, profile_path or ".", aoi, generated_at
    )
    license_text = job.get("licenseStatement") or (
        "Contains modified Copernicus Sentinel data. Mask licenses: "
        + "; ".join(sorted({v["license"] for v in masks.provenance.values()}))
    )
    if not isinstance(license_text, str) or not 0 < len(license_text) <= 512:
        raise Unavailable("Provide a source/mask attribution licenseStatement of at most 512 characters")
    grid = Grid.for_aoi(aoi)
    years = job.get("baselineYears", [])
    if (
        len(years) != 3
        or len(set(years)) != 3
        or any(isinstance(y, bool) or not isinstance(y, int) or y < 2017 or y >= generated_at.year for y in years)
    ):
        raise Unavailable("Exactly three distinct prior Sentinel-2 L2A baseline years are required")
    # Check all local prerequisites before any request that consumes provider quota.
    client = client or CDSE()
    cloud_limit = profile.thresholds["maximumTileCloudPercent"]
    current_scene = client.scene(grid, generated_at - timedelta(days=21), generated_at, cloud_limit)
    observed_at = utc(current_scene["properties"]["datetime"])
    if any(y >= observed_at.year for y in years):
        raise Unavailable("Exactly three distinct prior Sentinel-2 L2A baseline years are required")
    baseline_scenes = []
    season_days = profile.thresholds["seasonWindowDays"]
    for year in years:
        try:
            center = observed_at.replace(year=year)
        except ValueError:
            center = observed_at.replace(year=year, day=28)
        start, end = center - timedelta(days=season_days), center + timedelta(days=season_days)
        start = max(start, center.replace(month=1, day=1, hour=0, minute=0, second=0))
        end = min(end, center.replace(month=12, day=31, hour=23, minute=59, second=59))
        baseline_scenes.append(client.scene(grid, start, end, cloud_limit))
    baseline_dates = [utc(s["properties"]["datetime"]) for s in baseline_scenes]
    if {d.year for d in baseline_dates} != set(years) or any(d >= observed_at for d in baseline_dates):
        raise Unavailable("Baseline captures must be independent prior years in the requested seasons")
    rasters, provenance = [], []
    for scene in [current_scene, *baseline_scenes]:
        bands, source = client.raster(grid, scene)
        rasters.append(bands)
        provenance.append(source)
    detected, clear_fraction = classify(rasters[0], rasters[1:], grid, masks, profile)
    features = vectorize(detected, grid, masks, profile, observed_at, kinds)
    feed = {
        "type": "FeatureCollection",
        "schemaVersion": 1,
        "generatedAt": iso(generated_at),
        "source": {
            "identifier": "mikshat-cdse-s2-estimates",
            "name": "Mikshat Sentinel-2 estimates",
            "license": license_text,
            "attributionURL": "https://dataspace.copernicus.eu/",
            "landUseMaskVersion": masks.version,
        },
        "exclusions": {key: True for key in EXCLUSIONS},
        "features": features,
    }
    if len(json.dumps(feed, allow_nan=False).encode()) > MAX_BYTES:
        raise Unavailable("Feed exceeds 32 MiB; subdivide AOI")
    # The snapshot contains provenance even when a genuinely processed AOI has zero detections.
    return {
        "schemaVersion": 1,
        "coverage": mapping(masks.scope),
        "country": mapping(masks.country),
        "processedKinds": sorted(kinds),
        "feed": feed,
        "provenance": {
            "captures": provenance,
            "masks": masks.provenance,
            "profile": profile.value,
            "clearComparableFraction": clear_fraction,
            "resolutionMeters": 20,
            "gridCRS": grid.crs,
            "limitations": "Optical estimates at capture time; small pools may be missed. No depth or crossing safety inference.",
        },
    }


def publish(snapshot, destination):
    """Atomically replace one complete snapshot; failures preserve the previous dataset."""
    destination = Path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)
    encoded = json.dumps(snapshot, allow_nan=False, separators=(",", ":")).encode()
    if len(encoded) > 64 * 1024 * 1024:
        raise Unavailable("Snapshot exceeds 64 MiB")
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as handle:
            temporary = Path(handle.name)
            handle.write(encoded)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, destination)
    finally:
        if temporary and temporary.exists():
            temporary.unlink()
