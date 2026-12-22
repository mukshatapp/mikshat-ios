# Mikshat observation worker and API

This directory implements bounded, real Sentinel-2 L2A acquisition and processing, classified-raster mask import, and the native schema-v1 API. **No live dataset, OAuth account, masks or deployed endpoint are included.** The public API makes no CDSE requests. Missing data returns HTTP 503; uncovered regions return 409; neither becomes an empty success.

Default results use documented **experimental thresholds and `quality: low`**. They can be inspected as estimates but the current iOS client intentionally excludes low-quality observations from map/search eligibility. Creating a Copernicus account enables acquisition after real masks are supplied; it does not establish detector accuracy or make the feature production ready. There is no per-result approval workflow. A geographically scoped evaluation report can support a calibrated `moderate` profile. Do not label unevaluated estimates moderate merely to bypass the client filter.

## Copernicus account and OAuth setup

1. Open <https://dataspace.copernicus.eu/>, choose the avatar at the upper right, then **REGISTER**. Complete required fields, accept the terms/privacy policy and verify the email link. [Official registration instructions](https://documentation.dataspace.copernicus.eu/Registration.html).
2. Sign in to [Sentinel Hub Dashboard → User Settings](https://shapps.dataspace.copernicus.eu/dashboard/#/account/settings). Under **OAuth clients**, choose **Create**, give it a backend name and expiry. Leave the SPA/frontend option off.
3. Copy the Client ID and the once-shown Client Secret into server-side secret storage. Set `COPERNICUS_CLIENT_ID` and `COPERNICUS_CLIENT_SECRET` only in the worker environment. Do not put them in iOS, source control, a build argument or a chat. [Official OAuth instructions](https://documentation.dataspace.copernicus.eu/APIs/SentinelHub/Overview/Authentication.html).

The implementation uses the exact URLs in the current official examples:

| Operation | Endpoint | Reference |
| --- | --- | --- |
| Client-credentials token | `https://identity.dataspace.copernicus.eu/auth/realms/CDSE/protocol/openid-connect/token` | [Authentication](https://documentation.dataspace.copernicus.eu/APIs/SentinelHub/Overview/Authentication.html) |
| Catalog search | `https://sh.dataspace.copernicus.eu/catalog/v1/search` | [Catalog examples](https://documentation.dataspace.copernicus.eu/APIs/SentinelHub/Catalog.html) |
| Process | `https://sh.dataspace.copernicus.eu/process/v1` | [Sentinel-2 L2A examples](https://documentation.dataspace.copernicus.eu/APIs/SentinelHub/Process/Examples/S2L2A.html) |

These differ from older `/api/v1/...` examples. Process requests explicitly negotiate `Accept: application/tar` to receive both the GeoTIFF and capture metadata; a lone TIFF remains incomplete. OAuth/Catalog content negotiation is unchanged (the live Catalog returns `application/geo+json`). Tokens are cached until shortly before expiry. No provider error body or credential is logged; redirects are refused. HTTP failures stop the job without retrying a potentially quota-consuming request.

## Actual masks are required

Prepare a scoped, versioned mask bundle from licensed real sources:

- `country`: the actual Saudi boundary, with `countryCode: SA`.
- `urban` and `farms`: [ESA WorldCover](https://esa-worldcover.org/en/data-access) class **50** (built-up) and **40** (cropland) are starting inputs. The 2021 product needs updates or corroboration for newer development.
- `permanentWater`: real [JRC Global Surface Water](https://global-surface-water.appspot.com/download) or equivalent data. Select the classes for the actual downloaded product; a seasonality band and a transition band have different code lists. A conservative recurring-water exclusion may be appropriate. Do not treat imagery SCL water as a permanent-water history mask.
- `irrigation`: an independently sourced and maintained irrigation/canal/reservoir exclusion. WorldCover cropland alone does not demonstrate irrigation coverage. No complete Saudi irrigation dataset was acquired for this implementation.
- `terrain`: actual steep-slope/terrain-confounder exclusions from a documented DEM method. SCL topographic shadows are screened separately. Terrain data is an additional quality screen, not one of the four claimed land-use flags.

Each layer has an exclusion GeoJSON and a **coverage** GeoJSON identifying where its source was actually evaluated, including places with no excluded classes. Exclusion files may be empty FeatureCollections; coverage may not be empty. No-data gaps are not evidence of natural land. The worker rejects any layer whose coverage misses any Saudi part of the requested AOI. Geometry is clipped to the actual country boundary and the union of all exclusion layers before `landUse: natural` and the four exclusion flags are emitted.

The mask manifest has `version` (1–128 characters) and `layers` with all six names above. Every layer requires:

```json
{
  "file": "urban.geojson",
  "coverage": "urban.coverage.geojson",
  "source": "actual dataset and producer",
  "sourceURL": "https://the-actual-source/",
  "license": "actual redistribution license and attribution",
  "version": "actual product version",
  "method": "actual class selections, buffers and maintenance method",
  "updatedAt": "2026-01-01T00:00:00Z",
  "validUntil": "2026-12-31T00:00:00Z"
}
```

This is a metadata fragment, not a supplied mask. `country` additionally requires `countryCode: SA`. File paths stay within the bundle. Validity dates must reflect real maintenance/revalidation; extending a date does not update a historical map. Each source's license must permit the intended derivative display, offline storage and redistribution. The snapshot retains complete mask provenance; the feed carries a concise license statement and mask-bundle version.

`mask-raster` can import a **downloaded local**, single-band classified GeoTIFF. It preserves source no-data holes in coverage and never infers irrigation from cropland. For WorldCover, for example:

```bash
python -m mikshat_observations mask-raster --source /data/WorldCover.tif \
  --bbox 46,24,46.01,24.01 --classes 50 --output /data/masks/urban.geojson
```

This creates `urban.geojson` and `urban.coverage.geojson`. It does not create a complete mask bundle or claim source rights. Inputs are bounded to 100 km² and five million native raster pixels. Mosaicking and updating source rasters are operator tasks.

Some classified products encode no-data as a class without declaring TIFF nodata. Supply those actual legend values using `--nodata-values`, in addition to intrinsic raster masks. For example, the JRC 2024 seasonality legend identifies 255 as no-data, so that product requires `--nodata-values 255`; zero is valid "Not water" and remains covered. Check the exact product legend rather than transferring codes between seasonality/transition products. Selecting a declared no-data class as an exclusion is rejected. Polygonization preserves original global pixel indices and the source affine before AOI clipping, avoiding coverage lost through a rounded crop origin.

## Processing and limits

Run from this directory with Python 3.12:

```bash
python -m venv .venv
.venv/bin/pip install -r requirements-dev.txt
.venv/bin/python -m unittest discover -s tests -v
```

A local job JSON contains the geographic AOI and actual mask path:

```json
{
  "bbox": [46, 24, 46.01, 24.01],
  "kinds": ["spring", "water"],
  "masks": "/data/masks/manifest.json",
  "baselineYears": [2023, 2024, 2025]
}
```

These coordinates are a request example, not observations. Optionally set `profile` to a configuration file and `licenseStatement` to a verified concise attribution (max 512 characters). Otherwise the license string combines Copernicus attribution with the supplied mask licenses. Resolve job paths on the worker machine.

```bash
.venv/bin/python -m mikshat_observations process --job /data/job.local.json --output /data/snapshot.json
OBSERVATION_SNAPSHOT=/data/snapshot.json .venv/bin/python -m mikshat_observations serve
```

Only the explicitly invoked `process` command consumes provider quota. Each job is limited to 100 km², a 20 m UTM grid of at most 1024×1024 pixels, four Process calls, and twelve total HTTP requests. Long narrow AOIs can exceed the dimension cap even below 100 km²; subdivide them. Catalog queries exceeding 100 results are rejected without silent truncation. No nationwide loop, scheduler or automatic retry is installed. CPU, memory and storage costs are separate from CDSE quota; these request bounds are not a currency spending cap. Start with one small AOI and inspect actual processing-unit usage before enabling a schedule.

The worker:

1. Selects one Catalog scene covering the full grid from the previous 21 days and one matching seasonal capture in each of three distinct prior years. It requires a single tile/granule; cross-tile AOIs must be subdivided.
2. Requests B03/B04/B08/B11 reflectance, SCL and dataMask using nearest-neighbor sampling. Process uses the exact selected timestamp ±1 second, returns GeoTIFF plus scene metadata, and rejects missing, mixed-date or ambiguous-granule output. Actual capture dates are preserved separately from processing time.
3. Excludes SCL classes other than 4/5/6, invalid reflectance/no-data and a two-pixel neighborhood around quality failures. It requires comparable finite indices in at least 80% of the Saudi AOI across all four captures. Zero-reflectance/clouded images fail rather than becoming a valid empty collection.
4. Computes seasonal NDVI anomaly against the median of three prior-year observations. Temporary optical water uses MNDWI plus a vegetation screen and absence from the seasonal water baseline, then applies all masks.
5. Polygonizes detections, preserves holes, applies all exclusions, computes geodesic WGS84 areas, and writes an atomic complete snapshot with capture/mask/profile provenance. Failure leaves the prior snapshot intact.

Default experimental thresholds are NDVI ≥0.3, seasonal anomaly ≥0.15, MNDWI ≥0, water NDVI ≤0.2, baseline water frequency 0, and minimum area 1600 m². [MNDWI reference](https://doi.org/10.1080/01431160600589179). These numbers have **not** been calibrated against Saudi field observations. Estimates stay low quality, density unknown, trend unknown, and no rainfall time is invented. Three same-season scenes are a small baseline, not a full climatology. Small pools, cloud gaps, mixed pixels and changes between captures can be missed; no depth, current presence or crossing safety is inferred.

An optional profile has `schemaVersion: 1`, `version` and `thresholds` overriding documented defaults. To emit moderate quality, it must also provide a real scoped `coverage` GeoJSON and `validation` with `reportURL`, `referenceDataset`, `method`, `limitations`, measured `springPrecision`/`waterPrecision`, `validatedAt`, `validUntil`, and `quality: moderate`. These are evidence references, not an automatic accuracy certification. Do not populate them with placeholders. Calibration and independent evaluation remain prerequisites for eligible live discovery.

## Serving and deployment preparation

`GET /observations?bbox=west,south,east,north&kinds=spring,water&schema_version=1` returns `application/geo+json`. The API accepts the native 25,000 km² request limit but serves only **fully processed coverage and kinds**. A region larger than the generated coverage returns 409, without partial results. A truly processed region with no detections returns a valid empty collection. `/healthz` checks the process; `/readyz` requires a complete snapshot. Output remains subject to native limits: 32 MiB, 10,000 features, 500,000 total vertices, 50,000 vertices per feature, 128 rings per polygon and 256 polygon parts.

Build the Docker image from this directory. Its default command is `serve`; use `process --job ... --output ...` for a separately invoked worker. Mount real configuration/masks/output into `/data`; it is not present in the image. Keep CDSE secrets on the worker only. The API image works without OAuth and responds 503 until a complete snapshot is mounted.

For Google Cloud, the requested project is **`mukshat`**. No cloud identity, IAM role, billing, bucket, Secret Manager resource, image repository, Cloud Run service/job or schedule was created or verified here. Prepare two isolated identities: a worker with access only to its secrets/config/masks/output and a public read-only service with access only to published snapshots. Mount or copy an immutable published snapshot into the service, then replace it only after successful complete processing. Cloud Storage/FUSE synchronization and version promotion are deployment integration work; local atomic replacement alone is not a distributed publication protocol.

An initial Cloud Run deployment can use 1 CPU, 1 GiB RAM, concurrency 1 and max instances 1 for the read-only API, and a separately invoked 1 GiB worker with a short execution timeout. Set `OBSERVATION_SNAPSHOT` to the mounted file and put the final HTTPS `/observations` URL into the iOS configuration only after `/readyz` succeeds and evaluated results pass the native validator. Use least-privilege runtime service accounts, not a downloaded account key or a private credential in the mobile app. Do not expose the `process` command through the public API.

A credentialed interoperability probe verified real OAuth, Catalog and one tiny Process image through this worker. The successful Process result contained six finite bands on an 11×12 grid, 132 valid pixels, and capture metadata for `2026-12-20T07:43:13.758Z`. No credentials/tokens were printed or persisted. This is raw-image interoperability evidence, not detection accuracy, coverage, mask validation or app activation.

Real licensed masks (especially irrigation/terrain and current development), scoped detector evaluation, Cloud IAM/storage integration and an authorized deployment remain outstanding. Unit tests use temporary synthetic rasters and masks solely to verify behavior. The canonical native JSON Schema is checked in tests; Swift is not installed in this execution environment, so the Swift decoder must also be run by the iOS-capable CI before activation.
