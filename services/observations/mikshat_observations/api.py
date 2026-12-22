"""Read-only, bounded snapshot API; provider credentials are never needed here."""

import copy
from datetime import timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from urllib.parse import parse_qs, urlsplit

from shapely.geometry import mapping, shape
from shapely.ops import unary_union

from .common import (
    MAX_BYTES,
    MAX_FEATURES,
    MAX_VERTICES,
    Unavailable,
    check_geometry_limits,
    now,
    parts,
    polygon,
    read_json,
    region,
    surface_area,
    utc,
    vertex_count,
)
from .masks import EXCLUSIONS


class RequestError(ValueError):
    def __init__(self, status, message):
        self.status, self.message = status, message


def load_snapshot(path):
    snapshot = read_json(path, 64 * 1024 * 1024)
    try:
        feed = snapshot["feed"]
        if (
            snapshot["schemaVersion"] != 1
            or feed["schemaVersion"] != 1
            or feed["type"] != "FeatureCollection"
            or any(feed["exclusions"].get(k) is not True for k in EXCLUSIONS)
            or len(feed["features"]) > MAX_FEATURES
            or utc(feed["generatedAt"]) > now() + timedelta(minutes=5)
        ):
            raise Unavailable("Snapshot is incomplete or has an invalid feed contract")
        polygon(snapshot["coverage"])
        polygon(snapshot["country"])
        if not snapshot.get("provenance", {}).get("captures"):
            raise Unavailable("Snapshot is missing actual capture provenance")
        return snapshot
    except (KeyError, TypeError) as exc:
        raise Unavailable("Snapshot does not match the worker contract") from exc


def observations(snapshot, query):
    try:
        params = parse_qs(query, strict_parsing=True, keep_blank_values=True)
        if set(params) != {"bbox", "kinds", "schema_version"} or any(len(v) != 1 for v in params.values()):
            raise ValueError()
        if params["schema_version"] != ["1"]:
            raise ValueError()
        kinds = set(params["kinds"][0].split(","))
        if not kinds or not kinds <= {"spring", "water"}:
            raise ValueError()
        requested = region([float(v) for v in params["bbox"][0].split(",")], 25000)
    except (ValueError, KeyError) as exc:
        raise RequestError(400, "Expected schema_version=1, kinds=spring,water, and valid bbox <=25000 km2") from exc
    scope = requested.intersection(polygon(snapshot["country"]))
    if scope.is_empty:
        raise RequestError(422, "bbox has no Saudi coverage")
    if not polygon(snapshot["coverage"]).covers(scope) or not kinds <= set(snapshot["processedKinds"]):
        raise RequestError(
            409, "Complete processed coverage unavailable for this region/kinds; subdivide or await processing"
        )
    feed = copy.deepcopy(snapshot["feed"])
    selected = []
    for feature in feed["features"]:
        if feature["properties"]["kind"] not in kinds:
            continue
        clipped = shape(feature["geometry"]).intersection(scope)
        polygons = parts(clipped)
        if not polygons:
            continue
        geometry = unary_union(polygons)
        try:
            check_geometry_limits(geometry)
        except Unavailable as exc:
            raise RequestError(413, str(exc)) from exc
        point = geometry.representative_point()
        feature["geometry"] = mapping(geometry)
        feature["properties"]["areaSquareMeters"] = surface_area(geometry)
        feature["properties"]["referenceCoordinate"] = {"latitude": point.y, "longitude": point.x}
        selected.append(feature)
    feed["features"] = selected
    if sum(vertex_count(shape(f["geometry"])) for f in selected) > MAX_VERTICES:
        raise RequestError(413, "Response exceeds the geometry limit; subdivide the region")
    encoded = json.dumps(feed, allow_nan=False, separators=(",", ":")).encode()
    if len(encoded) > MAX_BYTES:
        raise RequestError(413, "Response exceeds 32 MiB; subdivide the region")
    return encoded


def handler(snapshot_path):
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            target = urlsplit(self.path)
            try:
                if target.path == "/healthz":
                    self.respond(200, b'{"status":"ok"}')
                    return
                if target.path not in ("/readyz", "/observations"):
                    raise RequestError(404, "Unknown endpoint")
                try:
                    snapshot = load_snapshot(snapshot_path)
                except (Unavailable, OSError, ValueError):
                    raise RequestError(
                        503, "No complete dataset. Configure CDSE OAuth and complete masks, then run worker"
                    ) from None
                if target.path == "/readyz":
                    self.respond(200, b'{"status":"ready"}')
                else:
                    self.respond(200, observations(snapshot, target.query), "application/geo+json")
            except RequestError as exc:
                self.respond(exc.status, json.dumps({"error": exc.message}).encode())
            except (KeyError, TypeError, ValueError, OSError):
                self.respond(503, b'{"error":"Generated dataset is invalid or unavailable"}')

        def respond(self, status, body, content_type="application/json"):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    return Handler


def serve():
    snapshot_path = os.environ.get("OBSERVATION_SNAPSHOT", "/data/snapshot.json")
    ThreadingHTTPServer(("0.0.0.0", int(os.environ.get("PORT", "8080"))), handler(snapshot_path)).serve_forever()
