import CarPlay
import UIKit

enum CarPlayDestinationMode: Equatable {
  case vehicle
  case direct
}

/// Interactive controls must belong to a CarPlay template, not the map's base view.
enum CarPlayActionTemplates {
  static func browseButtons(isRecording: Bool, search: @escaping () -> Void,
                            bookmarks: @escaping () -> Void, save: @escaping () -> Void,
                            toggleRecording: @escaping () -> Void)
    -> (leading: [CPBarButton], trailing: [CPBarButton]) {
    let searchButton = CPBarButton(title: L("search")) { _ in search() }
    searchButton.accessibilityLabel = L("search")
    let bookmarksButton = CPBarButton(title: L("bookmarks")) { _ in bookmarks() }
    bookmarksButton.accessibilityLabel = L("bookmarks")
    let saveButton = CPBarButton(title: L("mikshat_carplay_save_location")) { _ in save() }
    saveButton.accessibilityLabel = L("mikshat_carplay_save_location")
    return ([searchButton, bookmarksButton],
            [saveButton, recordingButton(isRecording: isRecording, handler: toggleRecording)])
  }

  static func recordingButton(isRecording: Bool, handler: @escaping () -> Void) -> CPBarButton {
    let symbol = isRecording ? "stop.circle.fill" : "record.circle"
    let button = CPBarButton(image: UIImage(systemName: symbol)!) { _ in handler() }
    button.accessibilityLabel = L(isRecording ? "stop_track_recording" : "mikshat_record_track")
    return button
  }

  static func endButton(handler: ((CPBarButton) -> Void)?) -> CPBarButton {
    let button = CPBarButton(image: UIImage(systemName: "xmark")!, handler: handler)
    button.accessibilityLabel = L("navigation_stop_button")
    return button
  }

  static func destinationModes(title: String,
                               onSelect: @escaping (CarPlayDestinationMode) -> Void) -> CPGridTemplate {
    let car = CPGridButton(titleVariants: [L("mikshat_car")], image: UIImage(systemName: "car.fill")!) { _ in
      onSelect(.vehicle)
    }
    car.accessibilityLabel = L("mikshat_car")
    let direct = CPGridButton(titleVariants: [L("mikshat_direct")],
                              image: UIImage(systemName: "location.north.fill")!) { _ in
      onSelect(.direct)
    }
    direct.accessibilityLabel = L("mikshat_direct")
    return CPGridTemplate(title: title, gridButtons: [car, direct])
  }
}
