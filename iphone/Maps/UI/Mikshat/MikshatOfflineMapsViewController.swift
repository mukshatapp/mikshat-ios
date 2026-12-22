import UIKit

/// Map Tiles API sessions permit online display. They do not grant a Google offline-area download licence.
@MainActor
final class MikshatOfflineMapsViewController: MWMViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    title = L("mikshat_offline_google_maps")
    view.backgroundColor = .systemBackground
    view.accessibilityIdentifier = "mikshat.offline.maps"
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 20
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    for key in ["mikshat_google_offline_not_available", "mikshat_google_offline_explanation",
                "mikshat_google_online_explanation", "mikshat_google_bundled_maps_note"] {
      let label = UILabel()
      label.text = L(key)
      label.font = MikshatFont.preferredFont(forTextStyle: key == "mikshat_google_offline_not_available" ? .headline : .body)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      stack.addArrangedSubview(label)
    }
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 24),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
    ])
  }
}
