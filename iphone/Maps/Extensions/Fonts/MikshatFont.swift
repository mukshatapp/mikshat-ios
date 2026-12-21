import CoreText
import UIKit

/// App-owned text uses the same Zain family as vector-map labels. System
/// fallbacks remain available for scripts and symbols not covered by Zain.
@objc(MikshatFont)
final class MikshatFont: NSObject {
  private static let registeredFonts: Void = {
    // The fonts folder is already copied into the app bundle as a resource
    // folder. The legacy filename contains the map's Zain-Bold face.
    let filenames = ["Zain-ExtraLight", "Zain-Light", "Zain-Regular",
                     "00_NotoNaskhArabic-Regular", "Zain-ExtraBold", "Zain-Black"]
    for filename in filenames {
      guard let url = Bundle.main.url(forResource: filename, withExtension: "ttf", subdirectory: "fonts") else {
        continue
      }
      CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }
  }()

  /// Returns an unscaled base font. Callers using a custom size may scale it
  /// once with UIFontMetrics or the existing FontStyle.dynamic mechanism.
  static func font(ofSize pointSize: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
    _ = registeredFonts
    let fallback = UIFont.systemFont(ofSize: pointSize, weight: weight)
    guard let primary = UIFont(name: faceName(for: weight), size: pointSize) else {
      return fallback
    }
    let descriptor = primary.fontDescriptor.addingAttributes([
      .cascadeList: [fallback.fontDescriptor],
    ])
    return UIFont(descriptor: descriptor, size: pointSize)
  }

  /// Keeps the map family and custom-font Dynamic Type metadata, using UIKit's
  /// exact preferred point size for the requested category.
  static func preferredFont(forTextStyle textStyle: UIFont.TextStyle,
                            compatibleWith traitCollection: UITraitCollection? = nil) -> UIFont {
    let template = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traitCollection)
    let traits = template.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
    let weight = (traits?[.weight] as? NSNumber).map { UIFont.Weight(rawValue: CGFloat($0.doubleValue)) } ?? .regular
    let defaultTraits = UITraitCollection(preferredContentSizeCategory: .large)
    let defaultSize = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: defaultTraits).pointSize
    let base = font(ofSize: defaultSize, weight: weight)
    let scaled = UIFontMetrics(forTextStyle: textStyle).scaledFont(for: base, compatibleWith: traitCollection)
    // A preferred system descriptor can override the custom face. Keep the
    // scaled Zain descriptor and change only its size to match the text style.
    return scaled.withSize(template.pointSize)
  }

  static func monospacedDigits(ofSize pointSize: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
    let base = font(ofSize: pointSize, weight: weight)
    let descriptor = base.fontDescriptor.addingAttributes([
      .featureSettings: [[UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                          UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector],
                         // Zain's tabular Arabic glyphs are reached through ss01.
                         [UIFontDescriptor.FeatureKey.type: kStylisticAlternativesType,
                          UIFontDescriptor.FeatureKey.selector: kStylisticAltOneOnSelector]],
    ])
    return UIFont(descriptor: descriptor, size: pointSize)
  }

  @objc(fontOfSize:weight:)
  static func objectiveCFont(ofSize pointSize: CGFloat, weight: CGFloat) -> UIFont {
    font(ofSize: pointSize, weight: UIFont.Weight(rawValue: weight))
  }

  @objc(preferredFontForTextStyle:)
  static func objectiveCPreferredFont(forTextStyle textStyle: String) -> UIFont {
    preferredFont(forTextStyle: UIFont.TextStyle(rawValue: textStyle))
  }

  private static func faceName(for weight: UIFont.Weight) -> String {
    switch weight.rawValue {
    case ..<UIFont.Weight.light.rawValue:
      return "Zain-ExtraLight"
    case ..<UIFont.Weight.regular.rawValue:
      return "Zain-Light"
    case ..<UIFont.Weight.semibold.rawValue:
      return "Zain-Regular"
    case ..<UIFont.Weight.heavy.rawValue:
      return "Zain-Bold"
    case ..<UIFont.Weight.black.rawValue:
      return "Zain-ExtraBold"
    default:
      return "Zain-Black"
    }
  }
}
