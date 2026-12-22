@testable import Organic_Maps__Debug_
import UIKit
import XCTest

final class MikshatTypographyTests: XCTestCase {
  @MainActor
  func testBundledMapFamilyPreservesAppTextSizesAndWeightHierarchy() {
    let weights: [(UIFont.Weight, String)] = [
      (.ultraLight, "Zain-ExtraLight"), (.light, "Zain-Light"),
      (.regular, "Zain-Regular"), (.medium, "Zain-Regular"),
      (.semibold, "Zain-Bold"), (.bold, "Zain-Bold"),
      (.heavy, "Zain-ExtraBold"), (.black, "Zain-Black"),
    ]
    for (weight, face) in weights {
      let font = MikshatFont.font(ofSize: 17, weight: weight)
      XCTAssertTrue(font.familyName.hasPrefix("Zain"))
      XCTAssertEqual(font.fontName, face)
      XCTAssertEqual(font.pointSize, 17)
    }
    XCTAssertEqual(UIFont.regular14.fontName, "Zain-Regular")
    XCTAssertEqual(UIFont.bold24.fontName, "Zain-Bold")
    // The 10% increase belongs to map labels, not to app text sizes.
    XCTAssertEqual(UIFont.regular14.pointSize, 14)
    XCTAssertEqual(UIFont.bold24.pointSize, 24)
  }

  @MainActor
  func testPreferredFontsScaleExactlyOnceAndKeepTheCustomFamily() {
    let categories: [UIContentSizeCategory] = [.small, .large, .extraExtraExtraLarge,
                                               .accessibilityExtraExtraExtraLarge]
    let styles: [(UIFont.TextStyle, String)] = [
      (.caption1, "Zain-Regular"), (.body, "Zain-Regular"),
      (.headline, "Zain-Bold"), (.title1, "Zain-Regular"),
    ]
    let defaultTraits = UITraitCollection(preferredContentSizeCategory: .large)
    for category in categories {
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      for (style, expectedFace) in styles {
        let font = MikshatFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        let defaultSize = UIFont.preferredFont(forTextStyle: style, compatibleWith: defaultTraits).pointSize
        guard let referenceBase = UIFont(name: expectedFace, size: defaultSize) else {
          XCTFail("Missing bundled reference font: \(expectedFace)")
          continue
        }
        // Custom-font metrics need not use the native system font's size curve.
        let reference = UIFontMetrics(forTextStyle: style).scaledFont(for: referenceBase, compatibleWith: traits)
        XCTAssertEqual(font.familyName, "Zain")
        XCTAssertEqual(font.fontName, expectedFace)
        XCTAssertEqual(font.pointSize, reference.pointSize, accuracy: 0.01)
        if category == .large {
          XCTAssertEqual(font.pointSize, defaultSize, accuracy: 0.01)
        }
      }
    }

    let originalCategory = UIApplication.shared.preferredContentSizeCategory
    let host = TypographyDynamicTypeHost()
    defer { host.close(restoring: originalCategory) }
    for (style, _) in styles {
      host.setCategory(.large)
      let custom = host.customLabel
      let reference = host.referenceLabel
      custom.font = MikshatFont.preferredFont(forTextStyle: style, compatibleWith: custom.traitCollection)
      reference.font = UIFont.preferredFont(forTextStyle: style, compatibleWith: reference.traitCollection)
      custom.adjustsFontForContentSizeCategory = true
      reference.adjustsFontForContentSizeCategory = true
      host.layout()
      let customBaseline = custom.font.pointSize
      let referenceBaseline = reference.font.pointSize
      XCTAssertEqual(custom.font.familyName, "Zain", style.rawValue)
      XCTAssertEqual(customBaseline, referenceBaseline, accuracy: 0.01, style.rawValue)

      // Verify the labels respond automatically, without assigning either font again.
      host.setCategory(.accessibilityExtraExtraExtraLarge)
      XCTAssertEqual(host.category, .accessibilityExtraExtraExtraLarge, style.rawValue)
      for label in [custom, reference] {
        XCTAssertEqual(label.traitCollection.preferredContentSizeCategory, .accessibilityExtraExtraExtraLarge,
                       style.rawValue)
      }
      XCTAssertGreaterThan(reference.font.pointSize, referenceBaseline, "Native control must grow: \(style.rawValue)")
      XCTAssertGreaterThan(custom.font.pointSize, customBaseline, "Custom font must grow: \(style.rawValue)")
      XCTAssertEqual(custom.font.familyName, "Zain", style.rawValue)
      let fresh = MikshatFont.preferredFont(forTextStyle: style, compatibleWith: custom.traitCollection)
      XCTAssertEqual(custom.font.pointSize, fresh.pointSize, accuracy: 0.01,
                     "Changing category and opening at that category must agree: \(style.rawValue)")

      host.setCategory(.large)
      XCTAssertEqual(host.category, .large, style.rawValue)
      for label in [custom, reference] {
        XCTAssertEqual(label.traitCollection.preferredContentSizeCategory, .large, style.rawValue)
      }
      XCTAssertEqual(reference.font.pointSize, referenceBaseline, accuracy: 0.01, style.rawValue)
      XCTAssertEqual(custom.font.pointSize, customBaseline, accuracy: 0.01, style.rawValue)
      XCTAssertEqual(custom.font.familyName, "Zain", style.rawValue)
    }
  }

  @MainActor
  func testExistingEmojiIconFontKeepsItsPrimaryFace() throws {
    let expected = try XCTUnwrap(UIFont(name: "OrganicMapsEmoji", size: 14))
    XCTAssertEqual(UIFont.emojiRegular14.fontName, expected.fontName)
    XCTAssertEqual(UIFont.emojiRegular14.pointSize, 14)
  }

  @MainActor
  func testTabularDigitsKeepTheMapFamilyAndStableWidths() {
    let font = MikshatFont.monospacedDigits(ofSize: 24, weight: .semibold)
    XCTAssertEqual(font.familyName, "Zain")
    for digits in ["0123456789", "٠١٢٣٤٥٦٧٨٩"] {
      let widths = digits.map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
      for width in widths {
        XCTAssertEqual(width, widths[0], accuracy: 0.1)
      }
    }
  }

  @MainActor
  func testArabicAndLatinTextWrapWithAccessibilityFonts() {
    let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
    let label = UILabel()
    label.numberOfLines = 0
    label.semanticContentAttribute = .forceRightToLeft
    label.font = MikshatFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
    label.text = "مكشات Mikshat 123 ١٢٣ — مناطق الربيع ومناقع الماء"
    let size = label.sizeThatFits(CGSize(width: 268, height: CGFloat.greatestFiniteMagnitude))
    XCTAssertTrue(size.width.isFinite && size.height.isFinite)
    XCTAssertLessThanOrEqual(size.width, 268.5)
    XCTAssertGreaterThan(size.height, label.font.lineHeight)
  }

  func testMapLabelsReceiveOneTenPercentIncreaseAtEveryAccessibilitySize() {
    let cases: [(UIContentSizeCategory, Double)] = [
      (.extraSmall, 0.8), (.small, 0.9), (.medium, 1.0), (.large, 1.0),
      (.extraLarge, 1.1), (.extraExtraLarge, 1.2), (.extraExtraExtraLarge, 1.3),
      (.accessibilityMedium, 1.4), (.accessibilityLarge, 1.5),
      (.accessibilityExtraLarge, 1.6), (.accessibilityExtraExtraLarge, 1.7),
      (.accessibilityExtraExtraExtraLarge, 1.8),
    ]
    for (category, existingScale) in cases {
      let actual = MapFontScaleFactor.value(for: category)
      XCTAssertEqual(actual, existingScale * 1.10, accuracy: 0.000001)
      XCTAssertEqual(MapFontScaleFactor.value(for: category), actual)
    }
    XCTAssertEqual(MapFontScaleFactor.value(for: UIContentSizeCategory(rawValue: "future-category")),
                   1.10, accuracy: 0.000001)
  }
}

@MainActor
private final class TypographyDynamicTypeHost {
  let customLabel = UILabel()
  let referenceLabel = UILabel()
  private let container = UIViewController()
  private let controller = UIViewController()
  private let window: UIWindow
  var category: UIContentSizeCategory { controller.traitCollection.preferredContentSizeCategory }

  init() {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
      $0.session.role == .windowApplication &&
        ($0.activationState == .foregroundActive || $0.activationState == .foregroundInactive)
    }
    let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    if let scene { window = UIWindow(windowScene: scene) }
    else { window = UIWindow(frame: frame) }
    window.frame = frame
    window.rootViewController = container
    container.loadViewIfNeeded()
    container.addChild(controller)
    controller.view.frame = container.view.bounds
    controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    container.view.addSubview(controller.view)
    controller.didMove(toParent: container)
    for (index, label) in [customLabel, referenceLabel].enumerated() {
      label.text = "مكشات 123"
      label.numberOfLines = 0
      label.frame = CGRect(x: 16, y: 16 + CGFloat(index) * 220, width: 358, height: 200)
      label.autoresizingMask = [.flexibleWidth]
      controller.view.addSubview(label)
    }
    window.isHidden = false
    layout()
  }

  func setCategory(_ category: UIContentSizeCategory) {
    container.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: controller)
    layout()
    notify(category)
    layout()
  }

  func layout() {
    for _ in 0..<4 {
      window.setNeedsLayout()
      container.view.setNeedsLayout()
      controller.view.setNeedsLayout()
      window.layoutIfNeeded()
      container.view.layoutIfNeeded()
      controller.view.layoutIfNeeded()
    }
  }

  func close(restoring category: UIContentSizeCategory) {
    container.setOverrideTraitCollection(nil, forChild: controller)
    layout()
    notify(category)
    layout()
    window.isHidden = true
    window.rootViewController = nil
  }

  private func notify(_ category: UIContentSizeCategory) {
    // UIKit documents this notification as the trigger for automatic font adjustment.
    NotificationCenter.default.post(name: UIContentSizeCategory.didChangeNotification, object: nil,
                                    userInfo: [UIContentSizeCategory.newValueUserInfoKey: category.rawValue])
  }
}
