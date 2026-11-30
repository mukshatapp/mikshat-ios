import Foundation

class CarplayPlaceholderView: UIView {
  private let containerView = UIView()
  private let imageView = UIImageView()
  private let descriptionLabel = UILabel()
  private let switchButton = UIButton(type: .system)
  private var imageSizeConstraints: [NSLayoutConstraint] = []
  private var descriptionSpacing: NSLayoutConstraint?
  private var switchSpacing: NSLayoutConstraint?

  override var isHidden: Bool {
    didSet { accessibilityViewIsModal = !isHidden }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    commonInit()
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    commonInit()
  }

  private func commonInit() {
    accessibilityIdentifier = "carplay.phonePlaceholder"
    accessibilityViewIsModal = !isHidden
    addSubview(containerView)

    imageView.image = UIImage(named: "ic_carplay_activated")
    imageView.contentMode = .scaleAspectFit
    containerView.addSubview(imageView)

    descriptionLabel.text = String(format: L("mikshat_carplay_phone_placeholder"), L("mikshat_app_name"))
    descriptionLabel.accessibilityIdentifier = "carplay.phonePlaceholder.description"
    descriptionLabel.setFontStyle(.bold24)
    descriptionLabel.textAlignment = .center
    descriptionLabel.numberOfLines = 0
    containerView.addSubview(descriptionLabel)

    switchButton.setStyleAndApply(.flatNormalButtonBig)
    switchButton.setTitle(L("car_continue_on_the_phone"), for: .normal)
    switchButton.accessibilityIdentifier = "carplay.phonePlaceholder.continue"
    switchButton.addTarget(self, action: #selector(onSwitchButtonTap), for: .touchUpInside)
    switchButton.titleLabel?.lineBreakMode = .byWordWrapping
    containerView.addSubview(switchButton)

    updateColors()
    setupConstraints()
  }

  override func applyTheme() {
    super.applyTheme()
    updateColors()
  }

  override func layoutSubviews() {
    let compact = bounds.width > bounds.height
    let imageSize: CGFloat = compact ? 80 : 160
    imageSizeConstraints.forEach { if $0.constant != imageSize { $0.constant = imageSize } }
    let descriptionGap: CGFloat = compact ? 16 : 32
    let switchGap: CGFloat = compact ? 16 : 24
    if descriptionSpacing?.constant != descriptionGap { descriptionSpacing?.constant = descriptionGap }
    if switchSpacing?.constant != switchGap { switchSpacing?.constant = switchGap }
    super.layoutSubviews()
  }

  private func updateColors() {
    backgroundColor = .carplayPlaceholderBackground
    isOpaque = true
    descriptionLabel.textColor = .blackSecondaryText
    switchButton.backgroundColor = .linkBlue
    switchButton.setTitleColor(.whitePrimaryText, for: .normal)
  }

  @objc private func onSwitchButtonTap(_: UIButton) {
    CarPlayService.shared.showOnPhone()
  }

  private func setupConstraints() {
    translatesAutoresizingMaskIntoConstraints = false

    containerView.translatesAutoresizingMaskIntoConstraints = false
    imageView.translatesAutoresizingMaskIntoConstraints = false
    descriptionLabel.translatesAutoresizingMaskIntoConstraints = false
    switchButton.translatesAutoresizingMaskIntoConstraints = false

    let horizontalPadding: CGFloat = 24

    imageSizeConstraints = [imageView.widthAnchor.constraint(equalToConstant: 160),
                            imageView.heightAnchor.constraint(equalToConstant: 160)]
    descriptionSpacing = descriptionLabel.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 32)
    switchSpacing = switchButton.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 24)

    NSLayoutConstraint.activate([
      containerView.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor),
      containerView.topAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.topAnchor),
      containerView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
      containerView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
      containerView.bottomAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor),

      imageView.topAnchor.constraint(equalTo: containerView.topAnchor),
      imageView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
      imageSizeConstraints[0], imageSizeConstraints[1],

      descriptionSpacing!,
      descriptionLabel.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: horizontalPadding),
      descriptionLabel.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -horizontalPadding),

      switchSpacing!,
      switchButton.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: horizontalPadding),
      switchButton.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -horizontalPadding),
      switchButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
      switchButton.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
    ])
  }
}
