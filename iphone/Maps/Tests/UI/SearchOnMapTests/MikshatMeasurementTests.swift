@testable import Organic_Maps__Debug_
import XCTest

final class MikshatMeasurementTests: XCTestCase {
  private let origin = MikshatMeasurementPoint(latitude: 0, longitude: 0)
  private let east = MikshatMeasurementPoint(latitude: 0, longitude: 1)

  func testSegmentsAreSummedInSelectionOrderIncludingReturnLeg() {
    var measurement = MikshatMeasurement()
    XCTAssertFalse(measurement.canSave)
    XCTAssertTrue(measurement.append(origin))
    XCTAssertFalse(measurement.canSave)
    XCTAssertTrue(measurement.append(east))
    XCTAssertTrue(measurement.append(origin))
    let degree = 6_378_000 * Double.pi / 180
    XCTAssertEqual(measurement.segmentDistances.count, 2)
    XCTAssertEqual(measurement.segmentDistances[0], degree, accuracy: 0.001)
    XCTAssertEqual(measurement.totalDistance, 2 * degree, accuracy: 0.001)
    XCTAssertTrue(measurement.canSave)
  }

  func testInvalidAndCoincidentPointsDoNotChangeTheDrawing() {
    var measurement = MikshatMeasurement()
    measurement.append(origin)
    for point in [origin, .init(latitude: 91, longitude: 0), .init(latitude: 0, longitude: -181),
                  .init(latitude: .nan, longitude: 0), .init(latitude: 0, longitude: .infinity)] {
      XCTAssertFalse(measurement.append(point))
    }
    XCTAssertEqual(measurement.points, [origin])
    XCTAssertFalse(measurement.movePoint(at: -1, to: east))
    XCTAssertFalse(measurement.movePoint(at: 1, to: east))
    XCTAssertFalse(measurement.movePoint(at: 0, to: .init(latitude: .infinity, longitude: 1)))
    XCTAssertEqual(measurement.points, [origin])
  }

  func testDraggingRecalculatesBothAdjacentSegmentsAndUndoRemovesLastPoint() {
    var measurement = MikshatMeasurement()
    [origin, east, origin].forEach { measurement.append($0) }
    XCTAssertFalse(measurement.movePoint(at: 1, to: origin))
    XCTAssertEqual(measurement.points[1], east)
    let fartherEast = MikshatMeasurementPoint(latitude: 0, longitude: 2)
    XCTAssertTrue(measurement.movePoint(at: 1, to: fartherEast))
    XCTAssertEqual(measurement.totalDistance, 4 * origin.distance(to: east), accuracy: 0.001)
    measurement.undo()
    XCTAssertEqual(measurement.points, [origin, fartherEast])
    XCTAssertTrue(measurement.canSave)
    measurement.undo()
    XCTAssertFalse(measurement.canSave)
    XCTAssertEqual(measurement.totalDistance, 0)
    measurement.undo()
    measurement.undo()
    XCTAssertTrue(measurement.points.isEmpty)
  }

  func testAntimeridianUsesShortArcAndEquivalentPointsCannotBeSaved() {
    let west = MikshatMeasurementPoint(latitude: 0, longitude: 179.9)
    let east = MikshatMeasurementPoint(latitude: 0, longitude: -179.9)
    XCTAssertEqual(west.distance(to: east), 6_378_000 * Double.pi / 900, accuracy: 0.001)
    let midpoint = west.interpolated(to: east, fraction: 0.5)
    XCTAssertEqual(abs(midpoint.longitude), 180, accuracy: 0.000001)
    XCTAssertEqual(midpoint.latitude, 0, accuracy: 0.000001)
    var measurement = MikshatMeasurement()
    measurement.append(.init(latitude: 0, longitude: 180))
    XCTAssertFalse(measurement.append(.init(latitude: 0, longitude: -180)))
    XCTAssertFalse(measurement.canSave)
  }

  func testGreatCircleSamplingHasCorrectEndpointsAndFiniteAntipodes() {
    let antipode = MikshatMeasurementPoint(latitude: 0, longitude: 180)
    XCTAssertEqual(origin.distance(to: antipode), 6_378_000 * Double.pi, accuracy: 0.001)
    XCTAssertEqual(origin.interpolated(to: antipode, fraction: 0), origin)
    XCTAssertEqual(origin.interpolated(to: antipode, fraction: 1), antipode)
    XCTAssertTrue(origin.interpolated(to: antipode, fraction: 0.5).isValid)
    let pole = MikshatMeasurementPoint(latitude: 90, longitude: 12)
    XCTAssertTrue(pole.interpolated(to: origin, fraction: 0.5).isValid)
  }
}
