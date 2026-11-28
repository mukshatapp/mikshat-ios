import CarPlay

final class SettingsTemplateBuilder {
  // MARK: - CPGridTemplate builder

  class func buildMapOptionsTemplate(for mapTemplate: CPMapTemplate, allowsPanning: Bool = true, northUp: Bool? = nil) -> CPGridTemplate {
    let targetNorthUp = !(northUp ?? CarPlayService.shared.isNorthUp)
    let orientationButton = createMapActionButton(
      title: L(targetNorthUp ? "mikshat_carplay_north_up" : "mikshat_carplay_heading_up"),
      image: UIImage(systemName: targetNorthUp ? "n.circle" : "arrow.up.circle")!,
      mapTemplate: mapTemplate
    ) { _ in
      if CarPlayService.shared.isNorthUp != targetNorthUp {
        CarPlayService.shared.toggleMapOrientation()
      }
    }
    var buttons = [orientationButton]
    if allowsPanning {
      buttons.append(createMapActionButton(title: L("mikshat_carplay_pan"),
                                           image: .btnCarplayPan,
                                           mapTemplate: mapTemplate) { template in
        template.showPanningInterface(animated: true)
      })
    }
    buttons.append(createMapActionButton(title: L("mikshat_carplay_trip_info"),
                                         image: UIImage(systemName: "info.circle")!,
                                         mapTemplate: mapTemplate) { _ in
      CarPlayService.shared.showTripInformation()
    })
    buttons.append(createMapActionButton(title: L("settings"), image: .icCarplaySettings,
                                         mapTemplate: mapTemplate) { _ in
      CarPlayService.shared.pushTemplate(buildGridTemplate(), animated: true)
    })
    return CPGridTemplate(title: L("mikshat_carplay_map_options"), gridButtons: buttons)
  }

  class func buildGridTemplate() -> CPGridTemplate {
    let actions = SettingsTemplateBuilder.buildGridButtons()
    return CPGridTemplate(title: L("settings"),
                          gridButtons: actions)
  }

  private class func buildGridButtons() -> [CPGridButton] {
    let options = RoutingOptions(routerType: .vehicle)
    return [createUnpavedButton(options: options),
            createTollButton(options: options),
            createFerryButton(options: options),
            createSpeedcamButton()]
  }

  // MARK: - CPGridButton builders

  private class func createMapActionButton(title: String, image: UIImage, mapTemplate: CPMapTemplate,
                                           action: @escaping (CPMapTemplate) -> Void) -> CPGridButton {
    CPGridButton(titleVariants: [title], image: image) { [weak mapTemplate] _ in
      guard let mapTemplate else { return }
      // CarPlay only presents the panning interface on a visible map template.
      CarPlayService.shared.performMapActionAfterDismissingOptions(for: mapTemplate, action: action)
    }
  }

  /// Toggle the displayed value, but load fresh options on tap to preserve changes made on the phone.
  private class func createTollButton(options: RoutingOptions) -> CPGridButton {
    let tollIconName = options.avoidToll ? "ic_carplay_toll_active" : "ic_carplay_toll"
    let avoidToll = !options.avoidToll
    return CPGridButton(titleVariants: [L("avoid_tolls")],
                        image: UIImage(named: tollIconName)!) { _ in
      let options = RoutingOptions(routerType: .vehicle)
      options.avoidToll = avoidToll
      options.save()
      CarPlayService.shared.updateRouteAfterChangingSettings()
      CarPlayService.shared.popTemplate(animated: true)
    }
  }

  private class func createUnpavedButton(options: RoutingOptions) -> CPGridButton {
    let unpavedIconName = options.avoidDirty ? "ic_carplay_unpaved_active" : "ic_carplay_unpaved"
    let avoidDirty = !options.avoidDirty
    return CPGridButton(titleVariants: [L("avoid_unpaved")],
                        image: UIImage(named: unpavedIconName)!) { _ in
      let options = RoutingOptions(routerType: .vehicle)
      options.avoidDirty = avoidDirty
      options.save()
      CarPlayService.shared.updateRouteAfterChangingSettings()
      CarPlayService.shared.popTemplate(animated: true)
    }
  }

  private class func createFerryButton(options: RoutingOptions) -> CPGridButton {
    let ferryIconName = options.avoidFerry ? "ic_carplay_ferry_active" : "ic_carplay_ferry"
    let avoidFerry = !options.avoidFerry
    return CPGridButton(titleVariants: [L("avoid_ferry")],
                        image: UIImage(named: ferryIconName)!) { _ in
      let options = RoutingOptions(routerType: .vehicle)
      options.avoidFerry = avoidFerry
      options.save()
      CarPlayService.shared.updateRouteAfterChangingSettings()
      CarPlayService.shared.popTemplate(animated: true)
    }
  }

  private class func createSpeedcamButton() -> CPGridButton {
    let isSpeedCamActivated = CarPlayService.shared.isSpeedCamActivated
    let speedcamIconName = isSpeedCamActivated ? "ic_carplay_speedcam_active" : "ic_carplay_speedcam"
    return CPGridButton(titleVariants: [L("speedcams_alert_title_carplay_1"),
                                        L("speedcams_alert_title_carplay_2")],
                        image: UIImage(named: speedcamIconName)!) { _ in
      CarPlayService.shared.isSpeedCamActivated = !isSpeedCamActivated
      CarPlayService.shared.popTemplate(animated: true)
    }
  }
}
