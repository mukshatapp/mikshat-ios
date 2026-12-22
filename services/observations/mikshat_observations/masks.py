"""Local, versioned exclusion data. Metadata alone never counts as an applied mask."""

from pathlib import Path
from shapely.ops import unary_union

from .common import Unavailable, load_geometry, now, utc

EXCLUSIONS = ("urban", "farms", "permanentWater", "irrigation")
FILTERS = (*EXCLUSIONS, "terrain")


def local_file(root, name):
    candidate = (root / name).resolve()
    if not candidate.is_relative_to(root.resolve()):
        raise Unavailable("Mask paths must stay inside their bundle")
    return candidate


class MaskBundle:
    def __init__(self, manifest, path, aoi, generated_at=None):
        generated_at = generated_at or now()
        self.version = manifest.get("version")
        if not isinstance(self.version, str) or not 0 < len(self.version) <= 128:
            raise Unavailable("Mask bundle requires a version")
        self.provenance = {}
        root = Path(path).parent
        layers = manifest.get("layers", {})
        for key in ("country", *FILTERS):
            if key not in layers:
                raise Unavailable("Missing actual mask layer: " + key)
            layer = layers[key]
            for field in ("source", "sourceURL", "license", "version", "method"):
                if not isinstance(layer.get(field), str) or not layer[field].strip():
                    raise Unavailable("Mask provenance missing: " + key + "." + field)
            if not layer["sourceURL"].startswith("https://"):
                raise Unavailable("Mask sourceURL must use HTTPS")
            if not utc(layer["updatedAt"]) <= generated_at <= utc(layer["validUntil"]):
                raise Unavailable("Mask expired or dated in the future: " + key)
            geometry = load_geometry(local_file(root, layer["file"]), allow_empty=(key != "country"))
            coverage = load_geometry(local_file(root, layer["coverage"]))
            if key == "country":
                if layer.get("countryCode") != "SA":
                    raise Unavailable("Country boundary must identify SA")
                self.country = geometry
                self.scope = aoi.intersection(self.country)
                if self.scope.is_empty:
                    raise Unavailable("AOI does not overlap the actual Saudi boundary")
            if not coverage.covers(self.scope):
                raise Unavailable("Mask coverage does not cover the entire Saudi AOI: " + key)
            self.provenance[key] = layer.copy()
            if key != "country":
                setattr(self, key, geometry)
        self.excluded = unary_union([getattr(self, k) for k in FILTERS])
        self.allowed = self.scope.difference(self.excluded)

    def clip(self, geometry):
        return geometry.intersection(self.allowed)
