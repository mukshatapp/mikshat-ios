import Foundation

/// Compile with the app's MikshatObservationData.swift; no independent decoder can drift from the client.
@main
struct ValidateObservationFeed {
  static func main() {
    do {
      guard (2...3).contains(CommandLine.arguments.count) else {
        throw ValidationError.usage
      }
      let input = URL(fileURLWithPath: CommandLine.arguments[1])
      let size = try input.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= 32 * 1024 * 1024 else { throw MikshatObservationError.responseTooLarge }
      let collection = try MikshatObservationCollection.decode(Data(contentsOf: input))
      guard collection.generatedAt <= Date().addingTimeInterval(300) else {
        throw MikshatObservationError.invalidCollection
      }
      if CommandLine.arguments.count == 3 {
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        try MikshatObservationCoding.encoder().encode(collection).write(to: output, options: .atomic)
      }
      print("Valid schema 1: \(collection.features.count) features; " +
        "\(collection.features.filter(\.isSearchEligible).count) eligible natural Saudi observations.")
    } catch {
      let message: String
      if error is ValidationError {
        message = "Usage: validate-observations INPUT.geojson [NORMALIZED.geojson]"
      } else if let error = error as? MikshatObservationError {
        message = "Invalid observation feed: \(error)"
      } else {
        message = "Unable to read or decode the observation feed."
      }
      FileHandle.standardError.write(Data((message + "\n").utf8))
      exit(1)
    }
  }

  private enum ValidationError: Error { case usage }
}
