import AppKit
import SwiftMath
import SwiftUI

/// Typesets LaTeX into images, with the metrics needed to sit them on a text baseline.
enum MathRenderer {
    final class Rendered {
        let image: NSImage
        /// How far the formula extends below the baseline.
        let descent: CGFloat

        init(image: NSImage, descent: CGFloat) {
            self.image = image
            self.descent = descent
        }
    }

    enum Ink: String {
        /// The colour of body text.
        case text
        /// The accent colour, for a revealed cloze answer.
        case accent
    }

    private static let cache: NSCache<NSString, Rendered> = {
        let cache = NSCache<NSString, Rendered>()
        cache.countLimit = 600
        return cache
    }()

    /// Returns nil when the LaTeX can't be parsed.
    static func render(
        _ latex: String, fontSize: CGFloat, display: Bool, ink: Ink = .text, scheme: ColorScheme
    ) -> Rendered? {
        let dark = scheme == .dark
        let key = "\(display ? "d" : "t")|\(fontSize)|\(ink.rawValue)|\(dark)|\(latex)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        var math = MathImage(
            latex: latex, fontSize: fontSize, textColor: colour(ink, dark: dark),
            labelMode: display ? .display : .text, textAlignment: .left)
        let (error, image, layout) = math.asImage()
        guard error == nil, let image, let layout, image.size.width > 0 else { return nil }

        let rendered = Rendered(image: image, descent: layout.descent)
        cache.setObject(rendered, forKey: key)
        return rendered
    }

    /// The system colour as it looks in light or dark mode, fixed so the image can be cached.
    private static func colour(_ ink: Ink, dark: Bool) -> NSColor {
        let dynamic: NSColor = ink == .accent ? .controlAccentColor : .labelColor
        var resolved = dynamic
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            resolved = NSColor(cgColor: dynamic.cgColor) ?? dynamic
        }
        return resolved
    }
}
