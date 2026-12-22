import CoreApi
import CoreLocation
import UIKit

struct MikshatSelectedRegion {
  let name: String
  let south: Double
  let north: Double
  let west: Double
  let east: Double
}

/// Selects bounds on the existing native map; it does not fetch or save map tiles.
@MainActor
enum MikshatRegionPicker {
  static func present(from presenter: UIViewController, title: String,
                      completion: @escaping (MikshatSelectedRegion) -> Void) {
    guard let map = MapViewController.shared(), let navigation = map.navigationController,
          presenter.navigationController === navigation else { return }
    MikshatOutdoorCoordinator.shared.prepareForRegionSelection()
    FrameworkHelper.stopLocationFollow()
    let stack = navigation.viewControllers
    navigation.setViewControllers([map], animated: false)
    let picker = MikshatRegionSelectionController(title: title) { [weak navigation] region in
      navigation?.setViewControllers(stack, animated: false)
      if let region { completion(region) }
    }
    map.addChild(picker)
    picker.view.frame = map.view.bounds
    picker.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    map.view.addSubview(picker.view)
    picker.didMove(toParent: map)
  }
}

private final class MikshatRegionSelectionView: UIView {
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self ? nil : hit
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}

@MainActor
private final class MikshatRegionSelectionController: UIViewController {
  private let heading: String
  private let completion: (MikshatSelectedRegion?) -> Void
  private let mask = CAShapeLayer()
  private let outline = CAShapeLayer()
  private let controls = UIStackView()
  private let controlsScroll = UIScrollView()
  private let message = UILabel()
  private var handles: [UIButton] = []
  private var selection = CGRect.zero
  private var previousSize = CGSize.zero
  private var selectionBoundary = CGRect.zero
  private var finished = false

  init(title: String, completion: @escaping (MikshatSelectedRegion?) -> Void) {
    heading = title
    self.completion = completion
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func loadView() { view = MikshatRegionSelectionView() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.layer.addSublayer(mask)
    view.layer.addSublayer(outline)
    mask.fillRule = .evenOdd
    mask.fillColor = UIColor.black.withAlphaComponent(0.25).cgColor
    outline.fillColor = UIColor.clear.cgColor
    outline.strokeColor = UIColor.systemGreen.cgColor
    outline.lineWidth = 2
    message.text = heading + "\n" + L("mikshat_region_hint")
    message.font = MikshatFont.preferredFont(forTextStyle: .subheadline)
    message.adjustsFontForContentSizeCategory = true
    message.numberOfLines = 0
    message.setContentCompressionResistancePriority(.required, for: .vertical)
    message.textAlignment = .center
    message.backgroundColor = .secondarySystemBackground
    let cancel = UIButton(type: .system)
    cancel.setTitle(L("cancel"), for: .normal)
    cancel.addTarget(self, action: #selector(cancelSelection), for: .touchUpInside)
    let done = UIButton(type: .system)
    done.setTitle(L("mikshat_region_select"), for: .normal)
    done.addTarget(self, action: #selector(confirmSelection), for: .touchUpInside)
    for button in [cancel, done] {
      button.titleLabel?.font = MikshatFont.preferredFont(forTextStyle: .body)
      button.titleLabel?.adjustsFontForContentSizeCategory = true
      button.titleLabel?.numberOfLines = 0
    }
    let actions = UIStackView(arrangedSubviews: [cancel, done])
    actions.distribution = .fillEqually
    controls.axis = .vertical
    controls.spacing = 8
    controls.backgroundColor = .secondarySystemBackground
    controls.layer.cornerRadius = 12
    controls.isLayoutMarginsRelativeArrangement = true
    controls.directionalLayoutMargins = .init(top: 8, leading: 12, bottom: 8, trailing: 12)
    controls.addArrangedSubview(message)
    controls.addArrangedSubview(actions)
    controlsScroll.translatesAutoresizingMaskIntoConstraints = false
    controlsScroll.backgroundColor = .secondarySystemBackground
    controlsScroll.layer.cornerRadius = 12
    controlsScroll.clipsToBounds = true
    controlsScroll.addSubview(controls)
    view.addSubview(controlsScroll)
    controls.translatesAutoresizingMaskIntoConstraints = false
    let naturalHeight = controlsScroll.heightAnchor.constraint(equalTo: controls.heightAnchor)
    naturalHeight.priority = .defaultHigh
    NSLayoutConstraint.activate([
      controlsScroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      controlsScroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      controlsScroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
      controlsScroll.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.45),
      controlsScroll.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 96),
      naturalHeight,
      controls.topAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.topAnchor),
      controls.bottomAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.bottomAnchor),
      controls.leadingAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.leadingAnchor),
      controls.trailingAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.trailingAnchor),
      controls.widthAnchor.constraint(equalTo: controlsScroll.frameLayoutGuide.widthAnchor),
      cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])
    for index in 0..<4 {
      let handle = UIButton(type: .system)
      handle.tag = index
      handle.setImage(UIImage(systemName: "circle.fill"), for: .normal)
      handle.tintColor = .systemGreen
      handle.accessibilityLabel = L("mikshat_region_corner") + " \(index + 1)"
      handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragHandle(_:))))
      handles.append(handle)
      view.addSubview(handle)
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let safe = view.safeAreaInsets
    let available = CGRect(x: safe.left + 30, y: safe.top + 30,
                           width: max(24, view.bounds.width - safe.left - safe.right - 60),
                           height: max(24, controlsScroll.frame.minY - safe.top - 60))
    if selection.isEmpty || previousSize != view.bounds.size || selectionBoundary != available {
      selection = available
      previousSize = view.bounds.size
      selectionBoundary = available
    }
    redraw()
  }

  private func redraw() {
    let path = UIBezierPath(rect: view.bounds)
    path.append(UIBezierPath(rect: selection))
    mask.path = path.cgPath
    outline.path = UIBezierPath(rect: selection).cgPath
    let corners = [CGPoint(x: selection.minX, y: selection.minY),
                   CGPoint(x: selection.maxX, y: selection.minY),
                   CGPoint(x: selection.maxX, y: selection.maxY),
                   CGPoint(x: selection.minX, y: selection.maxY)]
    for (handle, point) in zip(handles, corners) {
      handle.frame = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
    }
    view.bringSubviewToFront(controlsScroll)
  }

  @objc private func dragHandle(_ recognizer: UIPanGestureRecognizer) {
    guard let handle = recognizer.view else { return }
    let point = recognizer.location(in: view)
    let x = min(selectionBoundary.maxX, max(selectionBoundary.minX, point.x))
    let y = min(selectionBoundary.maxY, max(selectionBoundary.minY, point.y))
    let minimumWidth = min(80, selectionBoundary.width)
    let minimumHeight = min(80, selectionBoundary.height)
    var left = selection.minX, right = selection.maxX
    var top = selection.minY, bottom = selection.maxY
    switch handle.tag {
    case 0: left = min(x, right - minimumWidth); top = min(y, bottom - minimumHeight)
    case 1: right = max(x, left + minimumWidth); top = min(y, bottom - minimumHeight)
    case 2: right = max(x, left + minimumWidth); bottom = max(y, top + minimumHeight)
    default: left = min(x, right - minimumWidth); bottom = max(y, top + minimumHeight)
    }
    selection = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    redraw()
  }

  @objc private func confirmSelection() {
    guard presentedViewController == nil, let mapView = MapViewController.shared()?.mapView else { return }
    let screen = [CGPoint(x: selection.minX, y: selection.minY),
                  CGPoint(x: selection.maxX, y: selection.minY),
                  CGPoint(x: selection.maxX, y: selection.maxY),
                  CGPoint(x: selection.minX, y: selection.maxY)]
    let coordinates = screen.map {
      MikshatMapToolsBridge.coordinate(at: view.convert($0, to: mapView), contentScale: mapView.contentScaleFactor)
    }
    guard coordinates.allSatisfy(CLLocationCoordinate2DIsValid),
          let south = coordinates.map(\.latitude).min(), let north = coordinates.map(\.latitude).max(),
          let west = coordinates.map(\.longitude).min(), let east = coordinates.map(\.longitude).max(),
          south < north, west < east, east - west < 180 else {
      message.text = L("mikshat_region_invalid")
      return
    }
    let alert = UIAlertController(title: heading, message: L("mikshat_region_name"), preferredStyle: .alert)
    alert.addTextField { $0.placeholder = L("name") }
    alert.addAction(UIAlertAction(title: L("cancel"), style: .cancel))
    let save = UIAlertAction(title: L("save"), style: .default) { [weak self, weak alert] _ in
      let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !name.isEmpty else { return }
      self?.finish(.init(name: String(name.prefix(80)), south: south, north: north, west: west, east: east))
    }
    save.isEnabled = false
    alert.addAction(save)
    alert.textFields?.first?.addAction(UIAction { [weak alert, weak save] _ in
      save?.isEnabled = !(alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }, for: .editingChanged)
    present(alert, animated: true)
  }

  @objc private func cancelSelection() { finish(nil) }

  private func finish(_ region: MikshatSelectedRegion?) {
    guard !finished else { return }
    finished = true
    willMove(toParent: nil)
    view.removeFromSuperview()
    removeFromParent()
    completion(region)
  }
}
