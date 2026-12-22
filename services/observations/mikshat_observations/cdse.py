"""CDSE OAuth, Catalog and Process contracts. No automatic requests from the public API."""

from dataclasses import dataclass
from datetime import timedelta
import io
import json
import math
import os
import tarfile
import time
from urllib import error, parse, request

import numpy as np
from pyproj import Transformer
from rasterio.io import MemoryFile
from rasterio.transform import from_bounds
from shapely.geometry import box
from shapely.ops import transform

from .common import MAX_PIXELS, Unavailable, iso, polygon, utc

TOKEN_URL = "https://identity.dataspace.copernicus.eu/auth/realms/CDSE/protocol/openid-connect/token"
CATALOG_URL = "https://sh.dataspace.copernicus.eu/catalog/v1/search"
PROCESS_URL = "https://sh.dataspace.copernicus.eu/process/v1"

EVALSCRIPT = """//VERSION=3
function setup() {
  return {
    input: [{bands: ["B03", "B04", "B08", "B11", "SCL", "dataMask"],
      units: ["REFLECTANCE", "REFLECTANCE", "REFLECTANCE", "REFLECTANCE", "DN", "DN"]}],
    output: {id: "default", bands: 6, sampleType: "FLOAT32"}, mosaicking: "TILE"
  };
}
function evaluatePixel(samples) {
  if (!samples.length) return [0, 0, 0, 0, 0, 0];
  let s = samples[0];
  return [s.B03, s.B04, s.B08, s.B11, s.SCL, s.dataMask];
}
function updateOutputMetadata(scenes, inputMetadata, outputMetadata) {
  outputMetadata.userData = {tiles: scenes.tiles.map(t =>
    ({date: t.date, dataPath: t.dataPath, shId: t.shId}))};
}
"""


@dataclass
class Grid:
    bbox: tuple
    crs: str
    width: int
    height: int
    transform: object
    footprint: object

    @classmethod
    def for_aoi(cls, aoi):
        center = aoi.centroid
        epsg = 32600 + int((center.x + 180) // 6) + 1
        crs = "EPSG:" + str(epsg)
        project = Transformer.from_crs("EPSG:4326", crs, always_xy=True).transform
        unproject = Transformer.from_crs(crs, "EPSG:4326", always_xy=True).transform
        bounds = transform(project, aoi).bounds
        west, south = (math.floor(v / 20) * 20 for v in bounds[:2])
        east, north = (math.ceil(v / 20) * 20 for v in bounds[2:])
        width, height = int((east - west) / 20), int((north - south) / 20)
        if width > 1024 or height > 1024 or width * height > MAX_PIXELS:
            raise Unavailable("20 m Process grid exceeds 1024 pixels per dimension; subdivide AOI")
        bbox = (west, south, east, north)
        return cls(bbox, crs, width, height, from_bounds(*bbox, width, height), transform(unproject, box(*bbox)))


class Transport:
    def __call__(self, url, body, headers, maximum):
        req = request.Request(url, data=body, headers=headers, method="POST")

        # Neither credentials nor response bodies are included in errors/logs.
        class NoRedirect(request.HTTPRedirectHandler):
            def redirect_request(self, *args, **kwargs):
                return None

        try:
            with request.build_opener(NoRedirect).open(req, timeout=60) as response:
                data = response.read(maximum + 1)
                content_type = response.headers.get_content_type()
        except error.HTTPError as exc:
            raise Unavailable("CDSE request failed with HTTP " + str(exc.code)) from None
        except (error.URLError, TimeoutError, OSError):
            raise Unavailable("CDSE network request failed") from None
        if len(data) > maximum:
            raise Unavailable("CDSE response exceeds the bounded response limit")
        return content_type, data


class CDSE:
    def __init__(self, transport=None, client_id=None, client_secret=None):
        self.client_id = client_id or os.environ.get("COPERNICUS_CLIENT_ID")
        self.client_secret = client_secret or os.environ.get("COPERNICUS_CLIENT_SECRET")
        if not self.client_id or not self.client_secret:
            raise Unavailable("Missing COPERNICUS_CLIENT_ID / COPERNICUS_CLIENT_SECRET in server secret environment")
        self.transport = transport or Transport()
        self.token = None
        self.expires = 0
        self.requests = 0
        self.process_requests = 0

    def _send(self, url, value, form=False, maximum=2 * 1024 * 1024):
        self.requests += 1
        if self.requests > 12:
            raise Unavailable("Worker request budget exhausted (12 requests per job)")
        headers = {"Content-Type": "application/x-www-form-urlencoded" if form else "application/json"}
        if url == PROCESS_URL:
            headers["Accept"] = "application/tar"
        if not form:
            if not self.token or time.monotonic() >= self.expires:
                _, data = self._send(
                    TOKEN_URL,
                    {
                        "grant_type": "client_credentials",
                        "client_id": self.client_id,
                        "client_secret": self.client_secret,
                    },
                    form=True,
                )
                try:
                    token = json.loads(data)
                    self.token = token["access_token"]
                    lifetime = float(token["expires_in"])
                    if (
                        not isinstance(self.token, str)
                        or not self.token
                        or not math.isfinite(lifetime)
                        or lifetime < 60
                    ):
                        raise ValueError()
                    self.expires = time.monotonic() + lifetime - 30
                except (ValueError, KeyError, TypeError):
                    raise Unavailable("Invalid CDSE OAuth token response") from None
            headers["Authorization"] = "Bearer " + self.token
        body = parse.urlencode(value).encode() if form else json.dumps(value, allow_nan=False).encode()
        return self.transport(url, body, headers, maximum)

    def scene(self, grid, start, end, max_cloud):
        if start >= end or (end - start).days > 65:
            raise Unavailable("Catalog window must be positive and at most 65 days")
        _, raw = self._send(
            CATALOG_URL,
            {
                "bbox": list(grid.footprint.bounds),
                "datetime": iso(start) + "/" + iso(end),
                "collections": ["sentinel-2-l2a"],
                "limit": 100,
                "filter": {"op": "<=", "args": [{"property": "eo:cloud_cover"}, max_cloud]},
                "filter-lang": "cql2-json",
            },
        )
        try:
            value = json.loads(raw)
            if value.get("context", {}).get("next") is not None:
                raise Unavailable("Catalog query exceeds 100 results; reduce the AOI/time window")
            suitable = []
            for item in value["features"]:
                capture = utc(item["properties"]["datetime"])
                cloud = item["properties"].get("eo:cloud_cover")
                if cloud is None or not math.isfinite(cloud) or not 0 <= cloud <= max_cloud:
                    continue
                if start <= capture <= end and polygon(item["geometry"]).covers(grid.footprint):
                    suitable.append(item)
            if not suitable:
                raise Unavailable("No sufficiently clear, single-tile scene covers the complete AOI")
            suitable.sort(key=lambda f: utc(f["properties"]["datetime"]), reverse=True)
            return suitable[0]
        except (KeyError, TypeError, ValueError) as exc:
            if isinstance(exc, Unavailable):
                raise
            raise Unavailable("Invalid CDSE Catalog response") from None

    def raster(self, grid, scene):
        self.process_requests += 1
        if self.process_requests > 4:
            raise Unavailable("Process budget exhausted (four captures per job)")
        capture = utc(scene["properties"]["datetime"])
        epsg = grid.crs.split(":")[1]
        content_type, raw = self._send(
            PROCESS_URL,
            {
                "input": {
                    "bounds": {
                        "bbox": list(grid.bbox),
                        "properties": {"crs": "http://www.opengis.net/def/crs/EPSG/0/" + epsg},
                    },
                    "data": [
                        {
                            "type": "sentinel-2-l2a",
                            "dataFilter": {
                                "timeRange": {
                                    "from": iso(capture - timedelta(seconds=1)),
                                    "to": iso(capture + timedelta(seconds=1)),
                                },
                                "mosaickingOrder": "mostRecent",
                            },
                            "processing": {"upsampling": "NEAREST", "downsampling": "NEAREST", "harmonizeValues": True},
                        }
                    ],
                },
                "output": {
                    "width": grid.width,
                    "height": grid.height,
                    "responses": [
                        {"identifier": "default", "format": {"type": "image/tiff"}},
                        {"identifier": "userdata", "format": {"type": "application/json"}},
                    ],
                },
                "evalscript": EVALSCRIPT,
            },
            maximum=64 * 1024 * 1024,
        )
        if content_type not in ("application/x-tar", "application/tar"):
            raise Unavailable("Process response must include GeoTIFF and capture metadata in a tar archive")
        try:
            with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as archive:
                files = archive.getmembers()
                if len(files) != 2 or any(not f.isfile() or f.size > 32 * 1024 * 1024 for f in files):
                    raise Unavailable("Unexpected Process archive structure")
                tiff = next(f for f in files if f.name.endswith(".tif"))
                metadata = next(f for f in files if f.name.endswith(".json"))
                tiles = json.load(archive.extractfile(metadata))["tiles"]
                # A mosaic may not be represented by one invented observation date.
                if not tiles or any(utc(t["date"]) != capture for t in tiles):
                    raise Unavailable("Process scene dates are missing or differ from the selected capture")
                if len({t.get("dataPath") for t in tiles}) != 1 or not tiles[0].get("dataPath"):
                    raise Unavailable("Process response includes ambiguous or multiple source granules")
                with MemoryFile(archive.extractfile(tiff).read()) as memory:
                    with memory.open() as dataset:
                        if (
                            dataset.count != 6
                            or dataset.width != grid.width
                            or dataset.height != grid.height
                            or str(dataset.crs) != grid.crs
                            or not dataset.transform.almost_equals(grid.transform)
                        ):
                            raise Unavailable("Process GeoTIFF does not match the requested six-band 20 m grid")
                        bands = dataset.read().astype(np.float32)
                return bands, {
                    "catalogId": scene["id"],
                    "observedAt": iso(capture),
                    "tiles": tiles,
                    "tileCloudPercent": scene["properties"]["eo:cloud_cover"],
                }
        except (tarfile.TarError, StopIteration, KeyError, TypeError, ValueError) as exc:
            if isinstance(exc, Unavailable):
                raise
            raise Unavailable("Invalid Process raster or source metadata") from None
