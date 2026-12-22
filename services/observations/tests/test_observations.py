"""Synthetic contract fixtures only; never production observations."""

from datetime import datetime, timedelta, timezone
from http.server import ThreadingHTTPServer
import io
import json
import os
from pathlib import Path
import tarfile
import tempfile
from threading import Thread
import unittest
from unittest.mock import patch
from urllib import error, request
import numpy as np
from affine import Affine
from jsonschema import Draft202012Validator, FormatChecker
from rasterio.io import MemoryFile
from rasterio.windows import Window
from shapely.geometry import MultiPolygon, Polygon, box, mapping, shape
from mikshat_observations.api import RequestError, handler, load_snapshot, observations
from mikshat_observations.cdse import CATALOG_URL, PROCESS_URL, TOKEN_URL, CDSE, Grid
from mikshat_observations.common import Unavailable, check_geometry_limits, iso, polygon, region, surface_area, utc
from mikshat_observations.masks import EXCLUSIONS, FILTERS, MaskBundle
from mikshat_observations.pipeline import Profile, classify, publish, run
from mikshat_observations.raster_masks import convert

AT = datetime(2026, 4, 1, tzinfo=timezone.utc)
AOI = [46, 24, 46.01, 24.01]


def write(root, name, value):
    path = root / name
    path.write_text(json.dumps(value))
    return str(path)


def masks_fixture(root):
    country = box(45.99, 23.99, 46.02, 24.02)
    write(root, "country.geojson", mapping(country))
    write(root, "coverage.geojson", mapping(country))
    layers = {}
    for i, key in enumerate(("country", *FILTERS)):
        if key != "country":
            write(root, key + ".geojson", mapping(box(46.0005 + i * 0.001, 24.004, 46.001 + i * 0.001, 24.005)))
        layers[key] = {
            "file": key + ".geojson",
            "coverage": "coverage.geojson",
            "countryCode": "SA",
            "source": "Synthetic test",
            "sourceURL": "https://example.invalid/test",
            "license": "Test only",
            "version": "test-1",
            "method": "Test fixture",
            "updatedAt": "2026-01-01T00:00:00Z",
            "validUntil": "2027-01-01T00:00:00Z",
        }
    value = {"version": "synthetic-test-only", "layers": layers}
    return write(root, "masks.json", value), value


def scene(date):
    return {
        "id": "test-" + iso(date),
        "geometry": mapping(box(45, 23, 47, 25)),
        "properties": {"datetime": iso(date), "eo:cloud_cover": 2},
    }


def archive(grid, capture, tiles=None, wrong_width=False):
    bands = np.ones((6, grid.height, grid.width + int(wrong_width)), dtype="float32")
    bands[:4] = 0.2
    bands[4] = 4
    with MemoryFile() as memory:
        with memory.open(
            driver="GTiff",
            count=6,
            height=grid.height,
            width=bands.shape[2],
            dtype="float32",
            crs=grid.crs,
            transform=grid.transform,
        ) as dataset:
            dataset.write(bands)
        raster = memory.read()
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w") as tar:
        meta = {"tiles": tiles if tiles is not None else [{"date": iso(capture), "dataPath": "test/path", "shId": 1}]}
        for name, body in (("default.tif", raster), ("userdata.json", json.dumps(meta).encode())):
            info = tarfile.TarInfo(name)
            info.size = len(body)
            tar.addfile(info, io.BytesIO(body))
    return data.getvalue()


class FakeTransport:
    def __init__(self, grid, capture):
        self.calls = []
        self.catalog = {"features": [scene(capture)]}
        self.process = archive(grid, capture)

    def __call__(self, url, body, headers, maximum):
        self.calls.append((url, body, headers, maximum))
        if url == TOKEN_URL:
            return "application/json", b'{"access_token":"test-token","expires_in":300}'
        if url == CATALOG_URL:
            return "application/geo+json", json.dumps(self.catalog).encode()
        if url == PROCESS_URL:
            return "application/x-tar", self.process
        raise AssertionError("Unexpected network endpoint")


class FakeClient:
    def __init__(self):
        self.calls = []

    def scene(self, grid, start, end, cloud):
        self.calls.append((start, end))
        return scene(end - timedelta(days=1))

    def raster(self, grid, value):
        bands = np.ones((6, grid.height, grid.width), dtype="float32")
        bands[0], bands[1], bands[2], bands[3], bands[4] = 0.1, 0.2, 0.25, 0.2, 4
        if utc(value["properties"]["datetime"]).year == 2026:
            bands[1], bands[2] = 0.1, 0.7
            bands[0, 10:20, 10:20], bands[2, 10:20, 10:20], bands[3, 10:20, 10:20] = 0.4, 0.05, 0.05
        return bands, {"catalogId": value["id"], "observedAt": value["properties"]["datetime"], "tiles": []}


class BoundsTests(unittest.TestCase):
    def test_dates_and_bbox(self):
        self.assertEqual(utc("2026-04-01T03:00:00+03:00"), AT)
        with self.assertRaises(Unavailable):
            utc("2026-04-01")
        for bounds in ([46, 24, float("nan"), 25], [34, 16, 56, 33], [179, 24, -179, 25]):
            with self.subTest(bounds=bounds), self.assertRaises(Unavailable):
                region(bounds, 100)

    def test_grid_rejects_long_narrow_aoi_without_downsampling(self):
        with self.assertRaises(Unavailable):
            Grid.for_aoi(region([46, 24, 46.5, 24.001], 100))

    def test_geodesic_area_preserves_holes(self):
        exterior, hole = box(*AOI), box(46.002, 24.002, 46.004, 24.004)
        self.assertAlmostEqual(
            surface_area(exterior.difference(hole)), surface_area(exterior) - surface_area(hole), places=3
        )

    def test_native_feature_limits(self):
        polygons = MultiPolygon([box(i * 2, 0, i * 2 + 1, 1) for i in range(257)])
        holes = [box(i * 2, 0, i * 2 + 1, 1).exterior.coords for i in range(128)]
        for geometry in (polygons, Polygon(box(-1, -1, 300, 2).exterior.coords, holes)):
            with self.subTest(kind=geometry.geom_type), self.assertRaises(Unavailable):
                check_geometry_limits(geometry)
        angles = np.linspace(0, 2 * np.pi, 50001)
        with self.assertRaises(Unavailable):
            check_geometry_limits(Polygon(np.column_stack((np.cos(angles), np.sin(angles)))))


class ProviderTests(unittest.TestCase):
    def setUp(self):
        self.grid = Grid.for_aoi(region(AOI, 100))
        self.transport = FakeTransport(self.grid, AT)
        self.client = CDSE(self.transport, "test-id", "test-secret")

    def test_oauth_cached_catalog_and_process_contract(self):
        with patch.dict(os.environ, {"COPERNICUS_CLIENT_ID": "test-id", "COPERNICUS_CLIENT_SECRET": "test-secret"}, clear=True):
            self.client = CDSE(self.transport)
        with patch.dict(os.environ, {}, clear=True), self.assertRaisesRegex(Unavailable, "COPERNICUS_CLIENT_ID"):
            CDSE(self.transport)
        value = self.client.scene(self.grid, AT - timedelta(days=2), AT, 20)
        bands, provenance = self.client.raster(self.grid, value)
        self.assertEqual([c[0] for c in self.transport.calls], [TOKEN_URL, CATALOG_URL, PROCESS_URL])
        self.assertNotIn("Accept", self.transport.calls[1][2])
        self.assertEqual(bands.shape, (6, self.grid.height, self.grid.width))
        self.assertEqual(provenance["observedAt"], iso(AT))
        payload = json.loads(self.transport.calls[-1][1])
        data = payload["input"]["data"][0]
        self.assertEqual(data["processing"]["downsampling"], "NEAREST")
        self.assertEqual(
            utc(data["dataFilter"]["timeRange"]["to"]) - utc(data["dataFilter"]["timeRange"]["from"]),
            timedelta(seconds=2),
        )
        self.assertIn('"SCL", "dataMask"', payload["evalscript"])

    def test_catalog_never_truncates_or_accepts_partial_scene(self):
        self.transport.catalog["context"] = {"next": 100}
        with self.assertRaisesRegex(Unavailable, "100"):
            self.client.scene(self.grid, AT - timedelta(days=2), AT, 20)
        self.transport.catalog.pop("context")
        self.transport.catalog["features"][0]["geometry"] = mapping(box(46, 24, 46.005, 24.005))
        with self.assertRaisesRegex(Unavailable, "single-tile"):
            self.client.scene(self.grid, AT - timedelta(days=2), AT, 20)

    def test_process_negotiates_archive_and_rejects_a_lone_geotiff(self):
        with tarfile.open(fileobj=io.BytesIO(self.transport.process), mode="r:") as archive:
            raster = archive.extractfile("default.tif").read()

        def negotiated(url, body, headers, maximum):
            if url == PROCESS_URL and headers.get("Accept") != "application/tar":
                return "image/tiff", raster
            return self.transport(url, body, headers, maximum)

        client = CDSE(negotiated, "test-id", "test-secret")
        bands, metadata = client.raster(self.grid, scene(AT))
        self.assertEqual(bands.shape, (6, self.grid.height, self.grid.width))
        self.assertEqual(metadata["observedAt"], iso(AT))
        self.assertNotIn("Accept", self.transport.calls[0][2])
        self.assertEqual(self.transport.calls[-1][2]["Accept"], "application/tar")

        def incomplete(url, body, headers, maximum):
            if url == PROCESS_URL:
                return "image/tiff", raster
            return self.transport(url, body, headers, maximum)

        with self.assertRaisesRegex(Unavailable, "capture metadata"):
            CDSE(incomplete, "test-id", "test-secret").raster(self.grid, scene(AT))

    def test_process_rejects_mixed_dates_multiple_granules_and_wrong_dimensions(self):
        variants = (
            [{"date": iso(AT - timedelta(seconds=1)), "dataPath": "a"}],
            [{"date": iso(AT), "dataPath": "a"}, {"date": iso(AT), "dataPath": "b"}],
        )
        for tiles in variants:
            self.transport.process = archive(self.grid, AT, tiles)
            with self.assertRaises(Unavailable):
                self.client.raster(self.grid, scene(AT))
        self.transport.process = archive(self.grid, AT, wrong_width=True)
        with self.assertRaisesRegex(Unavailable, "grid"):
            self.client.raster(self.grid, scene(AT))

    def test_request_budget(self):
        for _ in range(4):
            self.client.raster(self.grid, scene(AT))
        with self.assertRaisesRegex(Unavailable, "four"):
            self.client.raster(self.grid, scene(AT))


class ProcessingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.path, self.manifest = masks_fixture(self.root)
        self.job = {"bbox": AOI, "masks": self.path, "baselineYears": [2023, 2024, 2025]}

    def tearDown(self):
        self.temp.cleanup()

    def test_quality_cannot_be_promoted_without_scoped_evaluation_evidence(self):
        profile = Profile({"schemaVersion": 1, "quality": "moderate"}, ".", region(AOI, 100), AT)
        self.assertEqual(profile.quality, "low")
        with self.assertRaisesRegex(Unavailable, "evidence"):
            Profile({"schemaVersion": 1, "validation": {"quality": "moderate"}}, ".", region(AOI, 100), AT)

    def test_missing_irrigation_and_repeated_baseline_fail_before_spend(self):
        del self.manifest["layers"]["irrigation"]
        write(self.root, "masks.json", self.manifest)
        client = FakeClient()
        with self.assertRaisesRegex(Unavailable, "irrigation"):
            run(self.job, client, AT)
        self.assertFalse(client.calls)
        self.path, self.manifest = masks_fixture(self.root)
        self.job["baselineYears"] = [2023, 2023, 2024]
        with self.assertRaisesRegex(Unavailable, "distinct"):
            run(self.job, client, AT)
        self.assertFalse(client.calls)

    def test_incomplete_expired_and_escaping_masks_rejected(self):
        for key, value in (
            ("coverage", "urban.geojson"),
            ("validUntil", "2025-01-01T00:00:00Z"),
            ("file", "../outside.geojson"),
        ):
            manifest = json.loads(json.dumps(self.manifest))
            manifest["layers"]["urban"][key] = value
            with self.subTest(key=key), self.assertRaises(Unavailable):
                MaskBundle(manifest, self.path, region(AOI, 100), AT)

    def test_clouds_and_baseline_shadows_excluded(self):
        grid = Grid.for_aoi(region(AOI, 100))
        current = FakeClient().raster(grid, scene(AT))[0]
        base = FakeClient().raster(grid, scene(AT.replace(year=2025)))[0]
        baseline = [base.copy() for _ in range(3)]
        current[4, 25, 25] = 9
        baseline[0][4, 35, 35] = 3
        masks = MaskBundle(self.manifest, self.path, region(AOI, 100), AT)
        profile = Profile({"schemaVersion": 1, "thresholds": {"minimumClearFraction": 0.5}}, ".", region(AOI, 100), AT)
        detected, _ = classify(current, baseline, grid, masks, profile)
        for y, x in ((25, 25), (35, 35), (34, 34)):
            self.assertFalse(detected["spring"][y, x])

    def test_unusable_or_zero_reflectance_is_not_empty_success(self):
        grid = Grid.for_aoi(region(AOI, 100))
        masks = MaskBundle(self.manifest, self.path, region(AOI, 100), AT)
        profile = Profile({"schemaVersion": 1}, ".", region(AOI, 100), AT)
        for scl, valid in ((0, 0), (4, 1)):
            bad = np.zeros((6, grid.height, grid.width), dtype="float32")
            bad[4], bad[5] = scl, valid
            with self.subTest(scl=scl), self.assertRaisesRegex(Unavailable, "clear"):
                classify(bad, [bad] * 3, grid, masks, profile)

    def test_processing_dates_quality_area_and_every_actual_mask(self):
        snapshot = run(self.job, FakeClient(), AT)
        feed = snapshot["feed"]
        masks = MaskBundle(self.manifest, self.path, region(AOI, 100), AT)
        self.assertEqual({f["properties"]["kind"] for f in feed["features"]}, {"spring", "water"})
        self.assertEqual(set(feed["exclusions"]), set(EXCLUSIONS))
        self.assertEqual(len(snapshot["provenance"]["captures"]), 4)
        for feature in feed["features"]:
            geom, props = polygon(feature["geometry"]), feature["properties"]
            self.assertLess(geom.intersection(masks.excluded).area, 1e-14)
            self.assertTrue(masks.country.covers(geom))
            self.assertEqual(props["observedAt"], "2026-03-31T00:00:00Z")
            self.assertEqual(props["quality"], "low")
            self.assertEqual(props["trend"], "unknown")
            self.assertNotIn("lastRainAt", props)
            self.assertAlmostEqual(props["areaSquareMeters"], surface_area(geom), places=3)
        schema_path = Path(__file__).resolve().parents[3] / "mikshat" / "observations" / "feed.schema.json"
        Draft202012Validator(json.loads(schema_path.read_text()), format_checker=FormatChecker()).validate(
            json.loads(json.dumps(feed))
        )

    def test_valid_processed_empty_is_distinct_from_unusable(self):
        class NoDetection(FakeClient):
            def raster(self, grid, value):
                return super().raster(grid, scene(AT.replace(year=2025)))

        snapshot = run(self.job, NoDetection(), AT)
        self.assertEqual(snapshot["feed"]["features"], [])
        self.assertGreater(snapshot["provenance"]["clearComparableFraction"], 0.8)
        self.assertEqual(
            json.loads(observations(snapshot, "bbox=46,24,46.01,24.01&kinds=spring,water&schema_version=1"))[
                "features"
            ],
            [],
        )

    def test_raster_import_keeps_actual_classes_and_nodata_coverage(self):
        grid = Grid.for_aoi(region(AOI, 100))
        source = self.root / "classes.tif"
        output = self.root / "urban-import.geojson"
        values = np.full((grid.height, grid.width), 40, dtype="uint8")
        values[10:20, 10:20] = 50
        values[25:30, 25:30] = 0
        with MemoryFile() as memory:
            with memory.open(
                driver="GTiff",
                count=1,
                height=grid.height,
                width=grid.width,
                dtype="uint8",
                nodata=0,
                crs=grid.crs,
                transform=grid.transform,
            ) as dataset:
                dataset.write(values, 1)
            source.write_bytes(memory.read())
        convert(source, AOI, [50], output)
        from mikshat_observations.common import load_geometry

        excluded = load_geometry(output)
        coverage = load_geometry(output.with_name("urban-import.coverage.geojson"))
        self.assertGreater(surface_area(excluded), 0)
        self.assertFalse(coverage.covers(box(*AOI)))
        self.assertLess(surface_area(excluded), surface_area(coverage))

    def test_raster_import_respects_semantic_nodata_without_tiff_nodata(self):
        affine = Affine(0.001, 0, 46, 0, -0.001, 24.01)
        source, output = self.root / "seasonality.tif", self.root / "seasonality.geojson"
        values = np.zeros((10, 10), dtype="uint8")
        values[2, 2], values[5, 5] = 12, 255
        with MemoryFile() as memory:
            with memory.open(driver="GTiff", count=1, height=10, width=10, dtype="uint8",
                             crs="EPSG:4326", transform=affine) as dataset:
                dataset.write(values, 1)
                self.assertIsNone(dataset.nodata)
            source.write_bytes(memory.read())
        convert(source, AOI, [12], output, nodata_values=[255])
        from mikshat_observations.common import load_geometry

        coverage = load_geometry(output.with_name("seasonality.coverage.geojson"))
        excluded = load_geometry(output)
        missing = Polygon([affine * p for p in ((5, 5), (6, 5), (6, 6), (5, 6))])
        nonwater = Polygon([affine * p for p in ((7, 7), (8, 7), (8, 8), (7, 8))])
        self.assertFalse(coverage.intersects(missing.representative_point()))
        self.assertTrue(coverage.covers(nonwater.representative_point()))
        self.assertLess(surface_area(excluded), surface_area(coverage))
        with self.assertRaisesRegex(Unavailable, "no-data"):
            convert(source, AOI, [255], output, nodata_values=[255])

    def test_raster_import_retains_worldcover_global_pixel_edges(self):
        # Real N24E045 grid metadata, with a sparse synthetic class patch only.
        affine = Affine(8.333333333333333e-05, 0, 45, 0, -8.333333333333333e-05, 27)
        bounds = [46.001, 24.001, 46.002, 24.002]
        source, output = self.root / "global-grid.tif", self.root / "global-import.geojson"
        with MemoryFile() as memory:
            with memory.open(
                driver="GTiff", count=1, height=36000, width=36000, dtype="uint8", nodata=0,
                crs="EPSG:4326", transform=affine, tiled=True, blockxsize=256, blockysize=256,
                compress="deflate", SPARSE_OK=True,
            ) as dataset:
                dataset.write(np.full((12, 12), 50, dtype="uint8"), 1, window=Window(12012, 35976, 12, 12))
            source.write_bytes(memory.read())
        convert(source, bounds, [50], output)
        from mikshat_observations.common import load_geometry

        excluded = load_geometry(output)
        coverage = load_geometry(output.with_name("global-import.coverage.geojson"))
        expected = box(*bounds)
        self.assertTrue(coverage.covers(expected))
        self.assertTrue(expected.covers(coverage))
        self.assertEqual(coverage.bounds, tuple(bounds))
        self.assertTrue(excluded.equals(coverage))

    def test_raster_import_rotated_and_sheared_grids_preserve_holes_and_clip(self):
        bounds = [46.003, 24.006, 46.018, 24.018]
        aoi = box(*bounds)
        affines = (
            Affine.translation(46, 24.02) * Affine.rotation(10) * Affine.scale(0.001, -0.001),
            Affine(0.001, 0.00015, 46, 0.0002, -0.001, 24.02),
        )
        for index, affine in enumerate(affines):
            with self.subTest(affine=affine):
                source, output = self.root / f"oriented-{index}.tif", self.root / f"oriented-{index}.geojson"
                values = np.full((20, 20), 50, dtype="uint8")
                values[8, 8] = 0
                with MemoryFile() as memory:
                    with memory.open(
                        driver="GTiff", count=1, height=20, width=20, dtype="uint8", nodata=0,
                        crs="EPSG:4326", transform=affine,
                    ) as dataset:
                        dataset.write(values, 1)
                    source.write_bytes(memory.read())
                convert(source, bounds, [50], output)
                from mikshat_observations.common import load_geometry

                coverage = load_geometry(output.with_name(f"oriented-{index}.coverage.geojson"))
                excluded = load_geometry(output)
                hole = Polygon([affine * p for p in ((8, 8), (9, 8), (9, 9), (8, 9))])
                expected = aoi.difference(hole)
                self.assertTrue(coverage.equals(expected))
                self.assertTrue(excluded.equals(expected))
                self.assertEqual(len(coverage.interiors), 1)
                self.assertFalse(coverage.intersects(hole.representative_point()))
                self.assertTrue(aoi.covers(coverage))

    def test_raster_import_rejects_transforms_unsupported_by_bounds_windowing(self):
        affines = (
            Affine(-0.001, 0, 46.02, 0, -0.001, 24.02),
            Affine(0.001, 0, 46, 0, 0.001, 24),
            Affine(0.001, 0.001, 46, -0.001, -0.001, 24.02),
        )
        for index, affine in enumerate(affines):
            with self.subTest(affine=affine):
                source = self.root / f"unsupported-{index}.tif"
                with MemoryFile() as memory:
                    with memory.open(
                        driver="GTiff", count=1, height=20, width=20, dtype="uint8", nodata=0,
                        crs="EPSG:4326", transform=affine,
                    ) as dataset:
                        dataset.write(np.full((20, 20), 50, dtype="uint8"), 1)
                    source.write_bytes(memory.read())
                with self.assertRaisesRegex(Unavailable, "transform.*bounds windowing"):
                    convert(source, [46.003, 24.006, 46.018, 24.018], [50], self.root / "unsupported.geojson")

    def test_api_partial_coverage_duplicates_and_clipping(self):
        snapshot = run(self.job, FakeClient(), AT)
        with self.assertRaises(RequestError) as ctx:
            observations(snapshot, "bbox=46,24,46.02,24.02&kinds=spring,water&schema_version=1")
        self.assertEqual(ctx.exception.status, 409)
        with self.assertRaises(RequestError):
            observations(snapshot, "bbox=46,24,46.01,24.01&kinds=water&kinds=spring&schema_version=1")
        feed = json.loads(observations(snapshot, "bbox=46.001,24.001,46.008,24.008&kinds=spring&schema_version=1"))
        self.assertTrue(feed["features"])
        for f in feed["features"]:
            self.assertEqual(f["properties"]["kind"], "spring")
            self.assertTrue(box(46.001, 24.001, 46.008, 24.008).covers(shape(f["geometry"])))

    def test_atomic_publish_preserves_prior_on_invalid_output(self):
        dest = self.root / "snapshot.json"
        dest.write_text("prior")
        with self.assertRaises(ValueError):
            publish({"bad": float("nan")}, dest)
        self.assertEqual(dest.read_text(), "prior")
        publish(run(self.job, FakeClient(), AT), dest)
        self.assertEqual(load_snapshot(dest)["feed"]["generatedAt"], iso(AT))

    def test_http_missing_dataset_is_503(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), handler(self.root / "missing.json"))
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with self.assertRaises(error.HTTPError) as ctx:
                request.urlopen("http://127.0.0.1:" + str(server.server_port) + "/observations")
            self.assertEqual(ctx.exception.code, 503)
            self.assertNotIn(b"FeatureCollection", ctx.exception.read())
        finally:
            server.shutdown()
            server.server_close()
            thread.join()


if __name__ == "__main__":
    unittest.main()
