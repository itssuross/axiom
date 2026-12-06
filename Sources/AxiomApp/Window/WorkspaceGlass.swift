import AppKit
import AxiomRender

extension NSGlassEffectView {
    convenience init(chromeCornerRadius: CGFloat) {
        self.init(frame: .zero)
        style = .regular
        cornerRadius = chromeCornerRadius
    }

    func applyChromeTheme(_ theme: EditorTheme) {
        tintColor = theme.chromeTint.map(NSColor.init(themeColor:))
            ?? NSColor(themeColor: theme.background).withAlphaComponent(0.16)
    }
}

extension NSColor {
    convenience init(themeColor color: RGBAColor) {
        self.init(srgbRed: CGFloat(color.r), green: CGFloat(color.g), blue: CGFloat(color.b), alpha: CGFloat(color.a))
    }
}
