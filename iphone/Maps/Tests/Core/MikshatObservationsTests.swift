import XCTest
@testable import Organic_Maps__Debug_

final class MikshatObservationsTests: XCTestCase {
  private let date = ISO8601DateFormatter().date(from: "2026-02-12T10:00:00Z")!
  private let region = MikshatObservationRegion(south: 24.70, west: 46.60, north: 24.90, east: 46.80)
  private let location = MikshatObservationCoordinate(latitude: 24.8, longitude: 46.7)

  func testGeoJSONLongitudeLatitudeAndPolygonHole() throws {
    var feature = fixtureFeature()
    feature["geometry"] = ["type": "Polygon", "coordinates": [
      [[46.60, 24.70], [46.80, 24.70], [46.80, 24.90], [46.60, 24.90], [46.60, 24.70]],
      [[46.69, 24.79], [46.71, 24.79], [46.71, 24.81], [46.69, 24.81], [46.69, 24.79]]
    ]]
    let observation = try decode(features: [feature]).features[0]
    XCTAssertEqual(observation.geometry.polygons[0][0][0].longitude, 46.60)
    XCTAssertEqual(observation.geometry.polygons[0][0][0].latitude, 24.70)
    XCTAssertFalse(observation.geometry.contains(location))
    XCTAssertTrue(observation.geometry.contains(.init(latitude: 24.75, longitude: 46.65)))
    XCTAssertNotNil(observation.referenceCoordinate)
    XCTAssertNotEqual(observation.referenceCoordinate, location)
  }

  func testRejectsOpenRingAndDuplicateFeatureIDs() throws {
    var feature = fixtureFeature()
    feature["geometry"] = ["type": "Polygon", "coordinates": [
      [[46.6, 24.7], [46.8, 24.7], [46.8, 24.9], [46.6, 24.9]]
    ]]
    XCTAssertThrowsError(try decode(features: [feature]))
    XCTAssertThrowsError(try decode(features: [fixtureFeature(), fixtureFeature()])) {
      XCTAssertEqual($0 as? MikshatObservationError, .duplicateFeature)
    }
  }

  func testRequiresCompleteLandUseMasks() throws {
    var feed = fixtureFeed(features: [fixtureFeature()])
    feed["exclusions"] = ["urban": true, "farms": false, "permanentWater": true, "irrigation": true]
    XCTAssertThrowsError(try MikshatObservationCollection.decode(JSONSerialization.data(withJSONObject: feed)))
  }

  func testTrendRequiresAnEarlierObservationAndRainRequiresItsOwnSource() throws {
    var properties = fixtureFeature()["properties"] as! [String: Any]
    properties["trend"] = "increasing"
    var feature = fixtureFeature()
    feature["properties"] = properties
    XCTAssertThrowsError(try decode(features: [feature])) {
      XCTAssertEqual($0 as? MikshatObservationError, .missingComparison)
    }
    properties["previousObservedAt"] = "2026-02-01T10:00:00Z"
    properties["lastRainAt"] = "2026-02-11T09:00:00Z"
    feature["properties"] = properties
    XCTAssertThrowsError(try decode(features: [feature]))
    properties["lastRainSource"] = "Test rain station"
    properties["lastRainSourceUpdatedAt"] = "2026-02-12T09:00:00Z"
    feature["properties"] = properties
    XCTAssertEqual(try decode(features: [feature]).features.count, 1)
  }

  func testBearingAndDistanceCalculatedFromEachCurrentLocation() {
    let north = MikshatObservationCoordinate(latitude: 25, longitude: 46.7)
    XCTAssertEqual(location.bearing(to: north)!, 0, accuracy: 0.001)
    XCTAssertEqual(north.bearing(to: location)!, 180, accuracy: 0.001)
    XCTAssertNil(location.bearing(to: location))
    XCTAssertGreaterThan(location.distance(to: north), 22_000)
    XCTAssertLessThan(location.distance(to: north), 23_000)
  }

  func testOfflineImportPersistsGeometryDatesAndLocalSearch() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = makeStore(directory: directory)
    let data = try JSONSerialization.data(withJSONObject: fixtureFeed(features: [fixtureFeature()]))
    let saved = try await store.importGeoJSON(data, name: "Test region", region: region)
    let reloaded = makeStore(directory: directory)
    let summaries = try await reloaded.savedPackages()
    XCTAssertEqual(summaries.count, 1)
    XCTAssertEqual(summaries[0].package.collection, saved.collection)
    let hits = try await reloaded.search(kind: .spring, near: location, query: "روضة", allowNetwork: false)
    XCTAssertEqual(hits.hits.count, 1)
    XCTAssertEqual(hits.hits[0].savedAt, date)
    let moved = try await reloaded.search(kind: .spring,
      near: .init(latitude: 24.82, longitude: 46.72), allowNetwork: false)
    XCTAssertNotEqual(hits.hits[0].distanceMeters, moved.hits[0].distanceMeters)
  }

  func testMasksQualityAndCountryExcludeFalseSearchCandidates() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var features = [fixtureFeature()]
    for (id, field, value) in [("farm", "landUse", "farm"), ("urban", "landUse", "urban"),
                               ("poor", "quality", "low"), ("outside", "countryCode", "QA")] {
      var feature = fixtureFeature(id: id)
      var properties = feature["properties"] as! [String: Any]
      properties[field] = value
      feature["properties"] = properties
      features.append(feature)
    }
    let store = makeStore(directory: directory)
    _ = try await store.importGeoJSON(JSONSerialization.data(withJSONObject: fixtureFeed(features: features)),
      name: "Test masks", region: region)
    let results = try await store.search(kind: .spring, near: location, allowNetwork: false)
    XCTAssertEqual(results.hits.map(\.observation.id), ["spring-1"])
  }

  func testOverlappingRegionsUseNewestObservationAndDeletingOnePreservesOther() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = makeStore(directory: directory)
    let older = try await store.importGeoJSON(
      JSONSerialization.data(withJSONObject: fixtureFeed(features: [fixtureFeature(observed: "2026-02-10T09:00:00Z")])),
      name: "Older", region: region)
    let newer = try await store.importGeoJSON(
      JSONSerialization.data(withJSONObject: fixtureFeed(features: [fixtureFeature(observed: "2026-02-11T09:00:00Z")])),
      name: "Newer", region: region)
    var results = try await store.search(kind: .spring, near: location, allowNetwork: false)
    XCTAssertEqual(results.hits.count, 1)
    XCTAssertEqual(results.hits[0].observation.observedAt, newer.collection.features[0].observedAt)
    try await store.remove(id: newer.id)
    results = try await store.search(kind: .spring, near: location, allowNetwork: false)
    XCTAssertEqual(results.hits[0].observation.observedAt, older.collection.features[0].observedAt)
    let remaining = try await store.savedPackages()
    XCTAssertEqual(remaining.count, 1)
  }

  func testFailedRefreshPreservesAtomicPreviousPackage() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let collection = try decode(features: [fixtureFeature()])
    let client = ObservationMutableClient(collection: collection)
    let date = date
    let store = MikshatObservationsStore(directory: directory, client: client, now: { date })
    let saved = try await store.download(name: "Test atomic", region: region)
    await client.setFailing()
    do { _ = try await store.refresh(id: saved.id); XCTFail("Expected failed refresh") } catch {}
    let reloaded = makeStore(directory: directory)
    let packages = try await reloaded.savedPackages()
    XCTAssertEqual(packages[0].package, saved)
  }

  func testMissingProviderIsExplicitWithoutInventingResults() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = makeStore(directory: directory)
    do {
      _ = try await store.search(kind: .water, near: location)
      XCTFail("Expected unavailable provider")
    } catch {
      XCTAssertEqual(error as? MikshatObservationError, .providerNotConfigured)
    }
  }

  func testEndpointRejectsInsecureOrCredentialBearingURLs() {
    XCTAssertFalse(MikshatObservationHTTPClient(endpoint: URL(string: "http://example.test/feed")).isConfigured)
    XCTAssertFalse(MikshatObservationHTTPClient(endpoint: URL(string: "https://user:pass@example.test/feed")).isConfigured)
    XCTAssertTrue(MikshatObservationHTTPClient(endpoint: URL(string: "https://example.test/feed")).isConfigured)
    let configured = MikshatObservationHTTPClient.configuredEndpoint(
      serviceConfiguration: ["MikshatObservationFeedURL": "https://example.test/v1/observations"],
      infoDictionary: ["MikshatObservationFeedURL": "https://legacy.example/feed"])
    XCTAssertEqual(configured?.absoluteString, "https://example.test/v1/observations")
    XCTAssertEqual(MikshatObservationHTTPClient.configuredEndpoint(serviceConfiguration: [:],
      infoDictionary: ["MikshatObservationFeedURL": "https://legacy.example/feed"])?.host, "legacy.example")
    XCTAssertNil(MikshatObservationHTTPClient.configuredEndpoint(serviceConfiguration: [:], infoDictionary: [:]))
    let invalidValues: [Any] = ["", " ", "$(MIKSHAT_OBSERVATION_FEED_URL)", "${FEED_URL}",
                               "http://example.test/feed", "https://user:secret@example.test/feed",
                               "https://example.test/feed#fragment", 123]
    for value in invalidValues {
      XCTAssertNil(MikshatObservationHTTPClient.configuredEndpoint(
        serviceConfiguration: ["MikshatObservationFeedURL": value], infoDictionary: [:]))
    }
  }

  func testCancellationPreservesPreviousPackage() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = ObservationMutableClient(collection: try decode(features: [fixtureFeature()]))
    let date = date
    let store = MikshatObservationsStore(directory: directory, client: client, now: { date })
    let saved = try await store.download(name: "Test cancellation", region: region)
    await client.setDelay(nanoseconds: 10_000_000_000)
    let refresh = Task { try await store.refresh(id: saved.id) }
    let began = await client.waitForFetchCount(2)
    XCTAssertTrue(began)
    refresh.cancel()
    do { _ = try await refresh.value; XCTFail("Cancelled refresh must not commit") }
    catch { XCTAssertTrue(error is CancellationError) }
    let restored = try await makeStore(directory: directory).savedPackages()
    XCTAssertEqual(restored[0].package, saved)
  }

  func testDeletingPackDuringRefreshDoesNotRecreateIt() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = ObservationMutableClient(collection: try decode(features: [fixtureFeature()]))
    let date = date
    let store = MikshatObservationsStore(directory: directory, client: client, now: { date })
    let saved = try await store.download(name: "Test concurrent deletion", region: region)
    await client.setDelay(nanoseconds: 100_000_000)
    let refresh = Task { try await store.refresh(id: saved.id) }
    let began = await client.waitForFetchCount(2)
    XCTAssertTrue(began)
    try await store.remove(id: saved.id)
    do { _ = try await refresh.value; XCTFail("Deleted pack must not reappear") }
    catch { XCTAssertEqual(error as? MikshatObservationError, .packageNotFound) }
    let remaining = try await makeStore(directory: directory).savedPackages()
    XCTAssertTrue(remaining.isEmpty)
  }

  func testSourceAndFeatureIDsCannotCollideThroughASeparator() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = makeStore(directory: directory)
    for (sourceID, featureID) in [("a", "b:c"), ("a:b", "c")] {
      var feed = fixtureFeed(features: [fixtureFeature(id: featureID)])
      var source = feed["source"] as! [String: Any]
      source["identifier"] = sourceID
      feed["source"] = source
      _ = try await store.importGeoJSON(JSONSerialization.data(withJSONObject: feed), name: sourceID, region: region)
    }
    let results = try await store.search(kind: .spring, near: location, allowNetwork: false)
    XCTAssertEqual(results.hits.count, 2)
    XCTAssertEqual(Set(results.hits.map(\.id)).count, 2)
  }

  private func makeStore(directory: URL) -> MikshatObservationsStore {
    let date = date
    return MikshatObservationsStore(directory: directory,
      client: MikshatObservationHTTPClient(endpoint: URL(string: "http://invalid.example")), now: { date })
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("observations-test-" + UUID().uuidString)
  }

  private func decode(features: [[String: Any]]) throws -> MikshatObservationCollection {
    try MikshatObservationCollection.decode(JSONSerialization.data(withJSONObject: fixtureFeed(features: features)))
  }

  private func fixtureFeature(id: String = "spring-1", observed: String = "2026-02-11T09:00:00Z") -> [String: Any] {
    ["type": "Feature", "id": id,
     "geometry": ["type": "Polygon", "coordinates": [
       [[46.60, 24.70], [46.80, 24.70], [46.80, 24.90], [46.60, 24.90], [46.60, 24.70]]]],
     "properties": ["kind": "spring", "name": "روضة الاختبار", "countryCode": "SA", "observedAt": observed,
                    "areaSquareMeters": 2_000_000, "density": "moderate", "trend": "unknown", "quality": "good",
                    "landUse": "natural"]]
  }

  private func fixtureFeed(features: [[String: Any]]) -> [String: Any] {
    ["type": "FeatureCollection", "schemaVersion": 1, "generatedAt": "2026-02-12T10:00:00Z",
     "source": ["identifier": "unit-test", "name": "Synthetic test fixture only", "license": "test-only",
                "landUseMaskVersion": "test-1"],
     "exclusions": ["urban": true, "farms": true, "permanentWater": true, "irrigation": true], "features": features]
  }
}

private actor ObservationMutableClient: MikshatObservationClient {
  nonisolated let isConfigured = true
  let collection: MikshatObservationCollection
  private var failing = false
  private var delay: UInt64 = 0
  private var fetchCount = 0
  init(collection: MikshatObservationCollection) { self.collection = collection }
  func setFailing() { failing = true }
  func setDelay(nanoseconds: UInt64) { delay = nanoseconds }
  func waitForFetchCount(_ count: Int) async -> Bool {
    for _ in 0..<1_000 {
      if fetchCount >= count { return true }
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return false
  }
  func fetch(region: MikshatObservationRegion,
             kinds: Set<MikshatObservationKind>) async throws -> MikshatObservationCollection {
    if failing { throw MikshatObservationError.httpStatus(503) }
    fetchCount += 1
    if delay > 0 { try await Task.sleep(nanoseconds: delay) }
    return collection
  }
}
