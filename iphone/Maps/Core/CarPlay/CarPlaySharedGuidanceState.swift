import CoreLocation

/// A chooser may outlive its destination, connection, or an entitlement refresh.
struct CarPlayDestinationSelectionState {
  private var generation: UInt64 = 0
  private var isClaimed = false

  mutating func begin() -> UInt64 {
    generation &+= 1
    isClaimed = false
    return generation
  }

  func matches(_ token: UInt64) -> Bool { generation == token }

  mutating func claim(_ token: UInt64) -> Bool {
    guard matches(token), !isClaimed else { return false }
    isClaimed = true
    return true
  }

  mutating func release(_ token: UInt64) {
    guard matches(token) else { return }
    isClaimed = false
  }

  mutating func invalidate() {
    generation &+= 1
    isClaimed = false
  }
}

struct CarPlayGuidanceIdentity: Equatable {
  enum Kind: Equatable {
    case vehicle
    case direct
  }

  let kind: Kind
  let latitude: Double
  let longitude: Double

  init?(kind: Kind, coordinate: CLLocationCoordinate2D) {
    guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
    self.kind = kind
    latitude = coordinate.latitude
    longitude = coordinate.longitude
  }
}

struct CarPlaySharedGuidanceState {
  enum Change: Equatable {
    case unchanged
    case started
    case changed
    case ended
  }

  private(set) var current: CarPlayGuidanceIdentity?

  mutating func update(_ identity: CarPlayGuidanceIdentity?) -> Change {
    guard identity != current else { return .unchanged }
    let previous = current
    current = identity
    if previous == nil {
      return .started
    }
    return identity == nil ? .ended : .changed
  }

  mutating func reset() {
    current = nil
  }
}
