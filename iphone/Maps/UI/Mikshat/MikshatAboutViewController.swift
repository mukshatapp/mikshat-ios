import UIKit

@MainActor
final class MikshatAboutViewController: UIViewController {
  static let storeURL = URL(string: "https://hdf.com.sa/ar")!

  private let openURL: (URL) -> Void
  private let scrollView = UIScrollView()
  private let card = UIStackView()
  private let titleLabel = UILabel()
  private let logoView = UIImageView()
  private let nameLabel = UILabel()
  private let descriptionLabel = UILabel()
  private let developerLabel = UILabel()
  private let closeButton = UIButton(type: .system)
  private let storeButton = UIButton(type: .system)

  init(openURL: @escaping (URL) -> Void = { UIApplication.shared.open($0) }) {
    self.openURL = openURL
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.accessibilityIdentifier = "mikshat.about"
    view.accessibilityViewIsModal = true
    view.backgroundColor = UIColor { traits in
      traits.userInterfaceStyle == .dark ? MikshatStyle.night : MikshatStyle.cream
    }

    let foreground = UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 0.70, green: 0.88, blue: 0.80, alpha: 1)
        : MikshatStyle.green
    }
    configure(titleLabel, key: "mikshat_about_title", identifier: "title", foreground: foreground)
    titleLabel.textAlignment = .natural
    titleLabel.accessibilityTraits.insert(.header)
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

    closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26)),
                         for: .normal)
    closeButton.tintColor = foreground
    closeButton.accessibilityIdentifier = "mikshat.about.close"
    closeButton.accessibilityLabel = L("close")
    closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
    closeButton.setContentHuggingPriority(.required, for: .horizontal)
    closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

    let header = UIStackView(arrangedSubviews: [titleLabel, closeButton])
    header.axis = .horizontal
    header.alignment = .center
    header.spacing = 16
    header.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(header)

    scrollView.accessibilityIdentifier = "mikshat.about.scroll"
    scrollView.alwaysBounceVertical = true
    scrollView.delaysContentTouches = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scrollView)

    card.axis = .vertical
    card.alignment = .fill
    card.spacing = 24
    card.isLayoutMarginsRelativeArrangement = true
    card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 32, leading: 24, bottom: 28, trailing: 24)
    card.backgroundColor = UIColor { traits in
      traits.userInterfaceStyle == .dark ? UIColor(red: 0.07, green: 0.16, blue: 0.19, alpha: 1) : .white
    }
    card.layer.cornerRadius = 28
    card.layer.cornerCurve = .continuous
    card.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(card)

    logoView.image = UIImage(named: "MikshatCompanyLogo")
    logoView.contentMode = .scaleAspectFit
    logoView.backgroundColor = .white
    logoView.layer.cornerRadius = 16
    logoView.clipsToBounds = true
    logoView.isAccessibilityElement = true
    logoView.accessibilityIdentifier = "mikshat.about.logo"
    logoView.accessibilityLabel = L("mikshat_about_developer")
    card.addArrangedSubview(logoView)

    configure(nameLabel, key: "mikshat_about_app_name", identifier: "name", foreground: foreground)
    configure(descriptionLabel, key: "mikshat_about_description", identifier: "description", foreground: foreground)
    configure(developerLabel, key: "mikshat_about_developer", identifier: "developer", foreground: foreground)
    [nameLabel, descriptionLabel, developerLabel].forEach(card.addArrangedSubview)

    storeButton.accessibilityIdentifier = "mikshat.about.store"
    storeButton.accessibilityLabel = L("mikshat_about_store")
    storeButton.addAction(UIAction { [weak self] _ in self?.openURL(Self.storeURL) }, for: .touchUpInside)
    card.addArrangedSubview(storeButton)
    card.setCustomSpacing(32, after: logoView)
    card.setCustomSpacing(32, after: descriptionLabel)
    card.setCustomSpacing(32, after: developerLabel)

    let preferredWidth = scrollView.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -32)
    preferredWidth.priority = .defaultHigh
    let preferredLogoHeight = logoView.heightAnchor.constraint(equalTo: logoView.widthAnchor, multiplier: 0.9)
    preferredLogoHeight.priority = UILayoutPriority(751)
    NSLayoutConstraint.activate([
      preferredWidth,
      scrollView.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
      scrollView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      scrollView.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      scrollView.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      header.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 8),
      header.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -8),
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
      closeButton.widthAnchor.constraint(equalToConstant: 44),
      closeButton.heightAnchor.constraint(equalToConstant: 44),
      scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 20),
      scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      card.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      card.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      card.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      card.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      card.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
      preferredLogoHeight,
      logoView.heightAnchor.constraint(lessThanOrEqualToConstant: 260),
      storeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
    ])
    updateFonts()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
      updateFonts()
    }
    setNeedsStatusBarAppearanceUpdate()
  }

  override var preferredStatusBarStyle: UIStatusBarStyle {
    traitCollection.userInterfaceStyle == .dark ? .lightContent : .darkContent
  }

  private func configure(_ label: UILabel, key: String, identifier: String, foreground: UIColor) {
    label.text = L(key)
    label.accessibilityIdentifier = "mikshat.about." + identifier
    label.textAlignment = .center
    label.textColor = foreground
    label.numberOfLines = 0
    label.adjustsFontForContentSizeCategory = true
  }

  private func updateFonts() {
    // Bound the header and action so the page stays scrollable in a short window.
    titleLabel.font = UIFontMetrics(forTextStyle: .title1)
      .scaledFont(for: MikshatFont.font(ofSize: 30, weight: .semibold), maximumPointSize: 42, compatibleWith: traitCollection)
    nameLabel.font = UIFontMetrics(forTextStyle: .title1)
      .scaledFont(for: MikshatFont.font(ofSize: 34, weight: .bold), compatibleWith: traitCollection)
    descriptionLabel.font = UIFontMetrics(forTextStyle: .body)
      .scaledFont(for: MikshatFont.font(ofSize: 21), compatibleWith: traitCollection)
    developerLabel.font = UIFontMetrics(forTextStyle: .headline)
      .scaledFont(for: MikshatFont.font(ofSize: 20, weight: .bold), compatibleWith: traitCollection)

    let actionFont = UIFontMetrics(forTextStyle: .headline)
      .scaledFont(for: MikshatFont.font(ofSize: 20), maximumPointSize: 28, compatibleWith: traitCollection)
    var configuration = UIButton.Configuration.filled()
    configuration.title = L("mikshat_about_store")
    configuration.baseBackgroundColor = MikshatStyle.green
    configuration.baseForegroundColor = .white
    configuration.background.cornerRadius = 20
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var attributes = incoming
      attributes.font = actionFont
      return attributes
    }
    storeButton.configuration = configuration
  }
}
