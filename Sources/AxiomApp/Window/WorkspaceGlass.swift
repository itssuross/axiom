import AppKit
import AxiomRender

extension NSGlassEffectView {
    convenience init(chromeCornerRadius: CGFloat) {
        self.init(frame: .zero)
        style = .regular
        cornerRadius = chromeCornerRadius
    }

    func applyChromeTheme(_ theme: EditorTheme) {
        if let explicitTint = theme.chromeTint {
            tintColor = NSColor(themeColor: explicitTint)
        } else {
            let defaultAlpha: CGFloat = theme.isDark ? 0.18 : 0.08
            tintColor = NSColor(themeColor: theme.background).withAlphaComponent(defaultAlpha)
        }
    }
}

extension NSColor {
    convenience init(themeColor color: RGBAColor) {
        self.init(srgbRed: CGFloat(color.r), green: CGFloat(color.g), blue: CGFloat(color.b), alpha: CGFloat(color.a))
    }
}
