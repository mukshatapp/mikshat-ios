struct MapInfo {
  let type: String
  let trips: [CPTrip]?
  var isPanning: Bool

  init(type: String, trips: [CPTrip]? = nil, isPanning: Bool = false) {
    self.type = type
    self.trips = trips
    self.isPanning = isPanning
  }
}
