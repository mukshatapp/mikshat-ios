"""Convert actual classified rasters to scoped exclusions and explicit no-data coverage."""

import json
import math
from pathlib import Path

from pyproj import Transformer
import numpy as np
import rasterio
from rasterio.features import shapes
from rasterio.windows import Window, from_bounds
from shapely.geometry import mapping, shape
from shapely.ops import transform, unary_union

from .common import Unavailable, parts, region


def convert(source, bbox, classes, output):
    aoi = region(bbox, 100)
    if not Path(source).is_file():
        raise Unavailable("Mask source must be a downloaded local raster file")
    with rasterio.open(source) as dataset:
        if dataset.crs is None or dataset.count != 1:
            raise Unavailable("Classified mask requires one georeferenced raster band")
        project = Transformer.from_crs("EPSG:4326", dataset.crs, always_xy=True).transform
        unproject = Transformer.from_crs(dataset.crs, "EPSG:4326", always_xy=True).transform
        projected = transform(project, aoi)
        requested = from_bounds(*projected.bounds, dataset.transform)
        left, top = math.floor(requested.col_off), math.floor(requested.row_off)
        right, bottom = math.ceil(requested.col_off + requested.width), math.ceil(requested.row_off + requested.height)
        requested = Window(left, top, right - left, bottom - top)
        window = requested.intersection(Window(0, 0, dataset.width, dataset.height))
        if window.width * window.height > 5_000_000:
            raise Unavailable("Mask import exceeds five million native pixels; subdivide AOI")
        values = dataset.read(1, window=window)
        valid = dataset.read_masks(1, window=window) > 0
        selected = np.isin(values, classes) & valid
        affine = dataset.window_transform(window)

        def vectorize(mask):
            polygons = [
                transform(unproject, shape(g)).intersection(aoi)
                for g, value in shapes(mask.astype("uint8"), mask=mask, transform=affine)
                if value == 1
            ]
            return unary_union([p for g in polygons for p in parts(g)])

        excluded, coverage = vectorize(selected), vectorize(valid)
    if coverage.is_empty:
        raise Unavailable("Source raster has no valid pixels for this AOI")
    output = Path(output)
    output.parent.mkdir(parents=True, exist_ok=True)

    def collection(geometry):
        return {
            "type": "FeatureCollection",
            "features": [{"type": "Feature", "properties": {}, "geometry": mapping(p)} for p in parts(geometry)],
        }

    output.write_text(json.dumps(collection(excluded), allow_nan=False))
    output.with_name(output.stem + ".coverage.geojson").write_text(json.dumps(collection(coverage), allow_nan=False))
