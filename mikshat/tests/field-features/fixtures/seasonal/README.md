Public source readback, 2026-12-31. These are actual provider files, not invented observations.
Origin: https://pub-3314452481f14e59ae53fc507ab08b5e.r2.dev
Catalogue path: /seasonal-urban/catalogue.json
Online index path is pinned by the catalogue; compressed bytes and SHA-256 are validated by the production decoder.
The source states EXPERIMENTAL_NOT_FIELD_VALIDATED. Prepared national scope does not imply complete observed coverage.
Attribution: Copernicus Sentinel 2026 / CDSE; ESA WorldCover 2021 (CC BY 4.0); OSM and geoBoundaries (ODbL).
Tests use a fixed readback date for protocol regression, never display these fixtures as live app observations.

SA-09.manifest.json and SA-09.metadata.json are actual public manifest and SQLite JSON metadata, exported without credentials. The standalone test builds only a metadata transport fixture to compare the two representations on both Darwin and Linux; this fixture is never shipped to the app as an observation database.

SA-09.interleaved-component.json preserves actual feature1919852 membership blocks from that same pinned package. Each block is internally sorted but their ranges interleave. PreparedComponents.java sorts the combined membership before duplicate checking and eight-neighbour connectivity. The regression also rejects duplicate members even when expired or manually excluded.
