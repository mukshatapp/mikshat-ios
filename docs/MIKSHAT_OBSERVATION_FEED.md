# Mikshat spring and temporary-water observations

The iOS client supports Saudi Arabia first. It does **not** ship a fabricated spring/water feed or imply
that a weather forecast detects vegetation or standing water. A licensed observation provider/backend
must be selected and operated before live discovery is available. Existing imported/downloaded packs
remain searchable when that provider is unavailable. Google satellite display access alone does not
provide this detection dataset or permit offline copying of Google imagery.

## Endpoint configuration

Set build variable `MIKSHAT_OBSERVATION_FEED_URL` to the operator's HTTPS endpoint. The app build writes
the public `MikshatObservationFeedURL` field into `MikshatServiceConfiguration.plist`; the same string
in Info.plist remains a legacy fallback. There is no default endpoint. HTTP URLs, credentials embedded
in URLs and redirects to another host are rejected. Do not put a private backend credential in this
client configuration. The [Copernicus backend](../services/observations/README.md) provides bounded
acquisition, real mask application and this API, but no live coverage or evaluated detector is included.

The GET request includes:

* `bbox=west,south,east,north`, WGS84 decimal degrees (no antimeridian crossing).
* `kinds=spring,water` (or either kind), stable ASCII values.
* `schema_version=1`.

Response: HTTP 200, `Content-Type: application/geo+json` or `application/json`, complete GeoJSON
FeatureCollection as below. Empty results must be an explicit valid empty collection; an unconfigured
or failed provider must not respond with invented sample observations. The server must not silently
truncate regional results; subdivide an oversized region or reject the request. Max client region
25,000 km², response 32 MiB, 10,000 features, 500,000 vertices total. The request is for observation
metadata/geometry, not a base-map or imagery download.

## Schema version 1

The machine-readable shape is [feed.schema.json](../mikshat/observations/feed.schema.json). Date ordering,
ring closure, ID uniqueness and cumulative limits are enforced by the app decoder as well.

```json
{
  "type": "FeatureCollection",
  "schemaVersion": 1,
  "generatedAt": "2026-02-12T10:00:00Z",
  "source": {
    "identifier": "your-stable-source-id",
    "name": "Your licensed observation provider",
    "license": "License permitting display, regional offline storage and redistribution",
    "attributionURL": "https://your-provider.example/attribution",
    "landUseMaskVersion": "your-versioned-border-and-land-use-mask"
  },
  "exclusions": {"urban": true, "farms": true, "permanentWater": true, "irrigation": true},
  "features": []
}
```

The example is a contract illustration with **no observation data and no operational endpoint**.
`generatedAt` is the dataset/source update time; it is not the imagery capture time or save time.
All dates are ISO 8601 with an explicit time zone; fractional seconds are accepted. Future update
times beyond a five-minute clock tolerance are rejected.

Every feature has a stable string `id`, `type: "Feature"`, a GeoJSON Polygon or MultiPolygon geometry,
and these properties:

| Property | Contract |
| --- | --- |
| `kind` | `spring` or `water` |
| `name` | Human-readable site name or descriptive location, 1–256 characters |
| `countryCode` | ISO country code; only `SA` is eligible in this release |
| `observedAt` | Actual usable satellite/radar capture or observation time, **not** processing time |
| `previousObservedAt` | Optional previous comparable capture; required and strictly earlier for a known trend |
| `lastRainAt` | Optional last recorded precipitation time from an identified precipitation source |
| `lastRainSource` | Source name, required when `lastRainAt` exists; never inferred from vegetation alone |
| `lastRainSourceUpdatedAt` | Actual precipitation source update, required with rain; at/after rain, no later than dataset update plus clock tolerance |
| `areaSquareMeters` | Positive finite estimated detected surface area, with holes excluded |
| `density` | For vegetation: `light`, `moderate`, `dense`, `unknown`; optional if unavailable |
| `trend` | `increasing`, `stable`, `decreasing`, `unknown`; water displays decreasing as receding |
| `quality` | `good`, `moderate`, `low`, `unknown`; only good/moderate are search/map eligible |
| `landUse` | `natural`, `urban`, `farm`, `permanent_water`, `irrigation`, `unknown`; only natural eligible |
| `referenceCoordinate` | Optional `{ "latitude": number, "longitude": number }` inside detected geometry |

Geometry coordinate order is **longitude, latitude**. Rings must close and contain at least four
positions. The first ring is the exterior and later rings are holes. MultiPolygon is preserved; holes
must not be flattened into filled land. Each feature permits ≤50,000 vertices, ≤256 polygons and
≤128 rings per polygon. The provider must supply valid non-self-intersecting topology and calculate
area geodesically after clipping masks. The client checks coordinates, closure, bounded structure,
feature IDs, required dates and reference-point containment; it does not repair provider topology.

## Provider obligations before enabling live discovery

The backend must clip the actual Saudi border and remove urban, agricultural, irrigation and permanent
water polygons **before** returning detections. `exclusions` declares those processing steps, and
`landUseMaskVersion` records which masks were used; these are not substitutes for performing them.
Unknown masks/quality must never be upgraded to good/natural. Common satellite cloud/shadow/snow
and terrain errors must be screened, with a documented density/trend classification and comparable
previous capture. Avoid broad bounding boxes filled green/blue or unreviewed pixel thresholds.

For spring, a provider may derive vegetation anomalies from licensed Sentinel/Landsat observations
with an appropriate seasonal baseline, quality flags and land-use exclusion. For pools, it may combine
validated optical/SAR water detection with permanent-water/irrigation masks. The app does not ship
an unvalidated detector. Actual usable observation age remains visible, independent of processing
frequency. Weather-only rainfall cannot prove that a pool remains present.

The selected contract must permit in-app polygons, local search, persistent regional downloads and
source/attribution display. Retain imagery/source update dates separately; do not rename downloaded
historical detections as current. No water depth, crossing safety or guaranteed vegetation is inferred.

## Persistent regional packs and imports

`MikshatObservationsStore.download(name:region:kinds:)` saves a typed regional package atomically in
Application Support/MikshatObservationRegions. `importGeoJSON(_:name:region:kinds:)` accepts the same
strict contract for a licensed direct data delivery; it is not a backdoor to load arbitrary unmasked GeoJSON.
Region packs include both geometry and searchable metadata, capture/rain/source/save dates, source,
license and masks. They do not contain base maps. Manual packs are not automatically purged; only
their own UUID file is removed on delete. Refresh leaves the previous file intact on network/validation
failure or cancellation. Limits: 25 packs, 32 MiB per pack, 200 MiB total.

Overlapping packs deduplicate using `(source.identifier, feature.id)`. The newest observation wins;
equal capture dates prefer the latest source update, then latest saved package. Deleting the newest
pack reveals any older overlapping pack without deleting that other pack. Distances and bearings
are recomputed from current GPS; names are indexed without case/Arabic diacritic/tatweel differences.
Downloaded/cached coverage and old capture dates are labeled. Spring observations older than 14
days and water older than 3 days are marked old, not erased. These display thresholds do not assert
an observation's physical validity or imply continuous live monitoring.

## Validating an operator delivery

The validator uses the **actual app decoder**, with no duplicate simplified schema implementation:

```bash
swiftc -parse-as-library \
  iphone/Maps/UI/Mikshat/Observations/MikshatObservationData.swift \
  mikshat/tools/observations/ValidateObservationFeed.swift \
  -o /tmp/validate-observations
/tmp/validate-observations /path/to/licensed-feed.geojson /tmp/normalized.geojson
```

The optional normalized output is canonical typed GeoJSON (MultiPolygon geometries, ISO dates),
written atomically. Synthetic feature fixtures belong only in tests and must never be deployed as
production data. `iphone/Maps/Tests/Core/MikshatObservationsTests.swift` exercises masks, independent
rain/trend dates, holes, local search, overlap/delete behavior, failed refresh and absent provider.
