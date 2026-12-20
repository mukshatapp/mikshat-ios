import Foundation

// swiftc iphone/Maps/UI/Mikshat/MikshatMeasurement.swift mikshat/tests/MeasurementTests.swift -o /tmp/mikshat-measurement-tests
@main
struct MeasurementTests {
  static func main() {
    let origin = MikshatMeasurementPoint(latitude: 0, longitude: 0)
    let east = MikshatMeasurementPoint(latitude: 0, longitude: 1)
    let degree = 6_378_000 * Double.pi / 180
    var measurement = MikshatMeasurement()
    precondition(!measurement.canSave)
    precondition(measurement.append(origin) && !measurement.canSave)
    precondition(!measurement.append(origin))
    for point in [MikshatMeasurementPoint(latitude: 91, longitude: 0), .init(latitude: 0, longitude: -181),
                  .init(latitude: .nan, longitude: 0), .init(latitude: 0, longitude: .infinity)] {
      precondition(!measurement.append(point), "Invalid coordinates cannot mutate the drawing")
    }
    precondition(measurement.points == [origin])
    precondition(measurement.append(east) && measurement.canSave)
    precondition(measurement.append(origin), "Returning to an earlier point is allowed")
    precondition(abs(measurement.totalDistance - 2 * degree) < 0.001, "Total must sum each selected segment")
    precondition(!measurement.movePoint(at: 1, to: origin), "Dragging cannot collapse an adjacent segment")
    precondition(!measurement.movePoint(at: -1, to: east))
    precondition(measurement.movePoint(at: 1, to: .init(latitude: 0, longitude: 2)))
    precondition(abs(measurement.totalDistance - 4 * degree) < 0.001, "Dragging changes both adjacent segments")
    measurement.undo()
    precondition(measurement.points.count == 2 && measurement.canSave)
    measurement.undo()
    precondition(!measurement.canSave && measurement.totalDistance == 0)
    measurement.undo()
    measurement.undo()
    precondition(measurement.points.isEmpty, "Undo on an empty drawing is safe")
    let a = MikshatMeasurementPoint(latitude: 0, longitude: 179.9)
    let b = MikshatMeasurementPoint(latitude: 0, longitude: -179.9)
    precondition(abs(a.distance(to: b) - degree / 5) < 0.001, "Antimeridian uses the short arc")
    precondition(abs(abs(a.interpolated(to: b, fraction: 0.5).longitude) - 180) < 0.000001)
    precondition(measurement.append(.init(latitude: 0, longitude: 180)))
    precondition(!measurement.append(.init(latitude: 0, longitude: -180)), "Equivalent antimeridian endpoints are duplicates")
    let antipode = MikshatMeasurementPoint(latitude: 0, longitude: 180)
    precondition(abs(origin.distance(to: antipode) - 6_378_000 * Double.pi) < 0.001)
    precondition(origin.interpolated(to: antipode, fraction: 0.5).isValid)
    print("PASS: geodesic measurement, point validation, dragging, undo, closed paths, antimeridian and antipodes")
  }
}
