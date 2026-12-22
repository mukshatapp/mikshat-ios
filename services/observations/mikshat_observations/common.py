"""Shared bounds, geometry and input validation."""

from datetime import datetime, timezone
import json
import math
from pathlib import Path

from pyproj import Geod
from shapely.geometry import box, shape
from shapely.geometry.polygon import orient
from shapely.ops import unary_union


class Unavailable(ValueError):
    """Required data or validated configuration is unavailable."""


GEOD = Geod(ellps="WGS84")
SA_ENVELOPE = box(34.0, 16.0, 56.0, 33.5)
MAX_PIXELS = 1024 * 1024
MAX_BYTES = 32 * 1024 * 1024
MAX_FEATURES = 10000
MAX_VERTICES = 500000


def utc(value):
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if parsed.tzinfo is None:
            raise ValueError()
        return parsed.astimezone(timezone.utc)
    except (ValueError, AttributeError) as exc:
        raise Unavailable("Expected a timezone-qualified ISO 8601 date") from exc


def iso(value):
    return value.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def now():
    return datetime.now(timezone.utc)


def read_json(path, max_bytes=MAX_BYTES):
    path = Path(path)
    if not path.is_file() or path.stat().st_size > max_bytes:
        raise Unavailable("Required JSON file is missing or exceeds its size limit")
    try:
        return json.loads(path.read_text(), parse_constant=lambda _: (_ for _ in ()).throw(ValueError()))
    except (ValueError, OSError) as exc:
        raise Unavailable("Invalid JSON input") from exc


def polygon(value, allow_empty=False):
    try:
        result = shape(value)
    except (ValueError, TypeError, KeyError) as exc:
        raise Unavailable("Invalid GeoJSON geometry") from exc
    if result.is_empty and allow_empty:
        return result
    if result.geom_type not in ("Polygon", "MultiPolygon") or not result.is_valid or result.is_empty:
        raise Unavailable("Expected valid, nonempty Polygon or MultiPolygon")
    if any(not math.isfinite(v) for v in result.bounds) or not box(-180, -90, 180, 90).covers(result):
        raise Unavailable("Geometry coordinates outside WGS84")
    return result


def load_geometry(path, allow_empty=False):
    value = read_json(path)
    if value.get("type") == "FeatureCollection":
        geometries = [polygon(f["geometry"]) for f in value["features"]]
        if not geometries and allow_empty:
            return unary_union([])
        result = unary_union(geometries)
        if result.is_empty:
            raise Unavailable("Geometry collection is empty")
        return polygon(result.__geo_interface__)
    return polygon(value.get("geometry", value), allow_empty=allow_empty)


def surface_area(geometry):
    """Geodesic WGS84 area; ring orientation preserves holes."""
    if geometry.geom_type == "Polygon":
        return abs(GEOD.geometry_area_perimeter(orient(geometry, sign=1))[0])
    return sum(surface_area(part) for part in geometry.geoms)


def region(values, limit_km2):
    if len(values) != 4 or not all(math.isfinite(v) for v in values):
        raise Unavailable("bbox requires four finite WGS84 coordinates")
    w, s, e, n = values
    if not (-180 <= w < e <= 180 and -90 <= s < n <= 90):
        raise Unavailable("Invalid or antimeridian-crossing bbox")
    result = box(w, s, e, n)
    if not result.intersects(SA_ENVELOPE):
        raise Unavailable("bbox must intersect Saudi Arabia")
    if surface_area(result) > limit_km2 * 1_000_000:
        raise Unavailable("bbox exceeds the configured area limit; subdivide it")
    return result


def parts(geometry):
    if geometry.geom_type == "Polygon":
        return [geometry] if not geometry.is_empty else []
    return [part for child in getattr(geometry, "geoms", []) for part in parts(child)]


def vertex_count(geometry):
    return sum(len(p.exterior.coords) + sum(len(r.coords) for r in p.interiors) for p in parts(geometry))


def check_geometry_limits(geometry):
    polygons = parts(geometry)
    if (
        not polygons
        or len(polygons) > 256
        or vertex_count(geometry) > 50000
        or any(1 + len(p.interiors) > 128 for p in polygons)
    ):
        raise Unavailable("Geometry exceeds native per-feature limits; subdivide the AOI")
