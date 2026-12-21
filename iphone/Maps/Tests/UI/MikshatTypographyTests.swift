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
    let styles: [UIFont.TextStyle] = [.caption1, .body, .headline, .title1]
    for category in categories {
      let traits = UITraitCollection(preferredContentSizeCategory: category)
      for style in styles {
        let font = MikshatFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        let reference = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        XCTAssertEqual(font.familyName, "Zain")
        XCTAssertEqual(font.pointSize, reference.pointSize, accuracy: 0.01)
        XCTAssertEqual(font.fontDescriptor.object(forKey: .textStyle) as? String, style.rawValue,
                       "Custom preferred fonts must retain their Dynamic Type text style")
      }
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
