import CarPlay
import UIKit

protocol CarPlayTripPanelDisplaying: AnyObject {
  var visibilityChanged: ((Bool) -> Void)? { get set }
  func show(on template: CPMapTemplate, snapshot: CarPlayTripMetrics.Snapshot,
            endGuidance: @escaping () -> Void, completion: @escaping (Bool) -> Void)
  func update(snapshot: CarPlayTripMetrics.Snapshot)
  func hide(completion: @escaping () -> Void)
}

/// Uses CarPlay's own interactive panel. The map's base view cannot receive taps.
final class CarPlayTripPanelPresenter {
  private final class Request {
    weak var template: CPMapTemplate?
    let identity: CarPlayGuidanceIdentity
    let snapshot: CarPlayTripMetrics.Snapshot
    let endGuidance: () -> Void

    init(template: CPMapTemplate, identity: CarPlayGuidanceIdentity,
         snapshot: CarPlayTripMetrics.Snapshot, endGuidance: @escaping () -> Void) {
      self.template = template
      self.identity = identity
      self.snapshot = snapshot
      self.endGuidance = endGuidance
    }
  }

  static var isSupported: Bool {
    if #available(iOS 27.0, *) { return true }
    return false
  }

  private let display: CarPlayTripPanelDisplaying?
  private var request: Request?
  private weak var activeTemplate: CPMapTemplate?
  private var activeIdentity: CarPlayGuidanceIdentity?
  private var generation: UInt64 = 0
  private var isPresenting = false
  private var presentingGeneration: UInt64?
  private var isDismissing = false
  var onEndControlAvailabilityChanged: ((Bool) -> Void)?
  private(set) var hasIntegratedEndControl = false {
    didSet {
      if oldValue != hasIntegratedEndControl {
        onEndControlAvailabilityChanged?(hasIntegratedEndControl)
      }
    }
  }

  init() {
    if #available(iOS 27.0, *) {
      display = CarPlayNativeTripPanelDisplay()
    } else {
      display = nil
    }
    observeVisibility()
  }

  init(display: CarPlayTripPanelDisplaying) {
    self.display = display
    observeVisibility()
  }

  func update(on template: CPMapTemplate, identity: CarPlayGuidanceIdentity,
              snapshot: CarPlayTripMetrics.Snapshot, endGuidance: @escaping () -> Void) {
    request = Request(template: template, identity: identity, snapshot: snapshot, endGuidance: endGuidance)
    renderRequestedPanel()
  }

  func hide() {
    request = nil
    dismissActivePanel()
  }

  private func observeVisibility() {
    display?.visibilityChanged = { [weak self] visible in
      guard let self, activeTemplate != nil, !isDismissing else { return }
      hasIntegratedEndControl = visible
    }
  }

  private func renderRequestedPanel() {
    guard !isDismissing, let display, let request, let template = request.template else { return }
    if activeIdentity != nil, activeTemplate !== template || activeIdentity != request.identity {
      dismissActivePanel()
      return
    }
    if activeTemplate == nil {
      generation &+= 1
      activeTemplate = template
      activeIdentity = request.identity
    }
    if hasIntegratedEndControl {
      display.update(snapshot: request.snapshot)
      return
    }
    guard !isPresenting else { return }
    isPresenting = true
    let presentedGeneration = generation
    presentingGeneration = presentedGeneration
    let identity = request.identity
    display.show(on: template, snapshot: request.snapshot, endGuidance: { [weak self, weak template] in
      guard let self, let template, generation == presentedGeneration,
            activeTemplate === template, activeIdentity == identity,
            let request = self.request, request.template === template, request.identity == identity else { return }
      request.endGuidance()
    }) { [weak self, weak template, weak display] success in
      guard let self, presentingGeneration == presentedGeneration else { return }
      presentingGeneration = nil
      isPresenting = false
      // The driver's session may end before the system acknowledges this show.
      // Wait for that acknowledgement before hiding, then show any replacement.
      if isDismissing {
        hideAcknowledgedPanel()
        return
      }
      guard let template, generation == presentedGeneration,
            activeTemplate === template, activeIdentity == identity else { return }
      hasIntegratedEndControl = success
      // A GPS update may arrive while CarPlay is showing the panel.
      if success, let current = self.request {
        display?.update(snapshot: current.snapshot)
      }
    }
  }

  private func dismissActivePanel() {
    guard !isDismissing else { return }
    guard activeIdentity != nil else {
      hasIntegratedEndControl = false
      renderRequestedPanel()
      return
    }
    generation &+= 1
    activeTemplate = nil
    activeIdentity = nil
    hasIntegratedEndControl = false
    isDismissing = true
    guard !isPresenting else { return }
    hideAcknowledgedPanel()
  }

  private func hideAcknowledgedPanel() {
    guard let display else {
      isDismissing = false
      return
    }
    display.hide { [weak self] in
      guard let self else { return }
      isDismissing = false
      renderRequestedPanel()
    }
  }
}

@available(iOS 27.0, *)
final class CarPlayNativeTripPanelDisplay: NSObject, CarPlayTripPanelDisplaying, CPMapPanel.Delegate {
  var visibilityChanged: ((Bool) -> Void)?
  private weak var template: CPMapTemplate?
  private var panel: CPMapPanel?

  static func estimates(for snapshot: CarPlayTripMetrics.Snapshot) -> CPTravelEstimates? {
    guard let distance = snapshot.distanceMeters, distance.isFinite, distance >= 0,
          let duration = snapshot.remainingTime, duration.isFinite, duration >= 0 else { return nil }
    return CPTravelEstimates(distanceRemaining: Measurement(value: distance, unit: UnitLength.meters),
                             timeRemaining: duration)
  }

  static func unavailableDetails(for snapshot: CarPlayTripMetrics.Snapshot) -> (title: String, detail: String) {
    let distance = snapshot.distanceMeters.flatMap { value in
      value.isFinite && value >= 0 ? DistanceFormatter.distanceString(fromMeters: value) : nil
    } ?? "—"
    return ("\(L("mikshat_remaining_distance")): \(distance)",
            "\(L("mikshat_remaining_time")): — · \(L("mikshat_arrival")): —")
  }

  private static func sections(for snapshot: CarPlayTripMetrics.Snapshot) -> [CPMapPanelSection] {
    guard estimates(for: snapshot) == nil else { return [] }
    let details = unavailableDetails(for: snapshot)
    let row = CPListItem(text: details.title, detailText: details.detail)
    let item = CPMapPanelItem(listItem: row)
    item.isEnabled = false
    return [CPMapPanelSection(title: nil, items: [item])]
  }

  static func makePanel(snapshot: CarPlayTripMetrics.Snapshot, endGuidance: @escaping () -> Void) -> CPMapPanel {
    let end = CPTextButton(title: "×", textStyle: .cancel) { _ in endGuidance() }
    end.accessibilityLabel = L("navigation_stop_button")
    let estimates = Self.estimates(for: snapshot)
    // CarPlay requires an estimate in the initializer, but its public property
    // is optional. Remove the placeholder before the panel is ever presented.
    let initialEstimates = estimates ?? CPTravelEstimates(distanceRemaining: Measurement(value: 0, unit: UnitLength.meters),
                                                           timeRemaining: 0)
    let configuration = CPMapPanelButtonConfiguration(primaryAction: end, secondaryButton: nil,
                                                       travelEstimates: initialEstimates)
    configuration.travelEstimates = estimates
    // The panel's system-managed footer contains both live estimates and the
    // end action. No fake touch control is drawn in the map's base view.
    let panel = CPMapPanel(title: nil, sections: sections(for: snapshot), buttonConfiguration: configuration)
    panel.showsCloseButton = false
    return panel
  }

  func show(on template: CPMapTemplate, snapshot: CarPlayTripMetrics.Snapshot,
            endGuidance: @escaping () -> Void, completion: @escaping (Bool) -> Void) {
    self.template = template
    let panel = self.panel ?? Self.makePanel(snapshot: snapshot, endGuidance: endGuidance)
    self.panel = panel
    panel.delegate = self
    update(snapshot: snapshot)
    template.showPanel(panel) { [weak self, weak panel] success, _ in
      guard let self, let panel, self.panel === panel else { return }
      completion(success)
    }
  }

  func update(snapshot: CarPlayTripMetrics.Snapshot) {
    panel?.buttonConfiguration?.travelEstimates = Self.estimates(for: snapshot)
    panel?.sections = Self.sections(for: snapshot)
  }

  func hide(completion: @escaping () -> Void) {
    let template = self.template
    panel?.delegate = nil
    panel = nil
    self.template = nil
    guard let template else {
      completion()
      return
    }
    template.hidePanel { _, _ in completion() }
  }

  func panelDidShow(_ panel: CPMapPanel) {
    guard self.panel === panel else { return }
    visibilityChanged?(true)
  }

  func panelDidHide(_ panel: CPMapPanel) {
    guard self.panel === panel else { return }
    visibilityChanged?(false)
  }
}
