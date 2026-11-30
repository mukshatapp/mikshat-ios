import CarPlay

final class SearchTemplateBuilder {
  // MARK: - CPSearchTemplate builder

  class func buildSearchTemplate() -> CPSearchTemplate {
    CPSearchTemplate()
  }

  /// Both native controls share the destination captured by the service; creating
  /// the screen alone never chooses a routing mode or starts a trip.
  class func buildNavigationModeTemplate(title: String,
                                        onSelect: @escaping (MWMRouterType) -> Void) -> CPGridTemplate {
    CarPlayActionTemplates.destinationModes(title: title) { mode in
      onSelect(mode == .vehicle ? .vehicle : .ruler)
    }
  }
}
