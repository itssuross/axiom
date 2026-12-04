import AxiomSyntax
import Foundation
import Metal
import simd

public struct RGBAColor: Sendable, Equatable {
    public let r: Float
    public let g: Float
    public let b: Float
    public let a: Float

    public init(r: Float, g: Float, b: Float, a: Float = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init?(hex: String) {
        let trimmed = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let utf8 = Array(trimmed.utf8)
        guard utf8.count == 6 || utf8.count == 8 else {
            return nil
        }

        guard let rByte = Self.parseHexByte(utf8[0], utf8[1]),
            let gByte = Self.parseHexByte(utf8[2], utf8[3]),
            let bByte = Self.parseHexByte(utf8[4], utf8[5])
        else {
            return nil
        }

        let aByte: UInt8
        if utf8.count == 8 {
            guard let parsed = Self.parseHexByte(utf8[6], utf8[7]) else {
                return nil
            }
            aByte = parsed
        } else {
            aByte = 255
        }

        self.r = Float(rByte) / 255.0
        self.g = Float(gByte) / 255.0
        self.b = Float(bByte) / 255.0
        self.a = Float(aByte) / 255.0
    }

    public var simd: SIMD4<Float> {
        SIMD4<Float>(r, g, b, a)
    }

    public var clearColor: MTLClearColor {
        MTLClearColor(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
    }

    private static func parseHexByte(_ high: UInt8, _ low: UInt8) -> UInt8? {
        guard let hi = hexNibble(high), let lo = hexNibble(low) else {
            return nil
        }
        return (hi << 4) | lo
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }
}

public struct EditorTheme: Sendable, Equatable {
    public let name: String
    public let isDark: Bool
    public let background: RGBAColor
    public let foreground: RGBAColor
    public let gutterBackground: RGBAColor
    public let gutterSeparator: RGBAColor
    public let lineNumber: RGBAColor
    public let activeLineNumber: RGBAColor
    public let currentLineHighlight: RGBAColor
    public let selection: RGBAColor
    public let cursor: RGBAColor

    public init(
        name: String,
        isDark: Bool,
        background: RGBAColor,
        foreground: RGBAColor,
        gutterBackground: RGBAColor,
        gutterSeparator: RGBAColor,
        lineNumber: RGBAColor,
        activeLineNumber: RGBAColor,
        currentLineHighlight: RGBAColor,
        selection: RGBAColor,
        cursor: RGBAColor
    ) {
        self.name = name
        self.isDark = isDark
        self.background = background
        self.foreground = foreground
        self.gutterBackground = gutterBackground
        self.gutterSeparator = gutterSeparator
        self.lineNumber = lineNumber
        self.activeLineNumber = activeLineNumber
        self.currentLineHighlight = currentLineHighlight
        self.selection = selection
        self.cursor = cursor
    }

    public static let axiomDark = EditorTheme(
        name: "axiom-dark",
        isDark: true,
        background: RGBAColor(hex: "#14161B")!,
        foreground: RGBAColor(hex: "#E6EAF2")!,
        gutterBackground: RGBAColor(hex: "#101216")!,
        gutterSeparator: RGBAColor(hex: "#252934")!,
        lineNumber: RGBAColor(hex: "#5B6275")!,
        activeLineNumber: RGBAColor(hex: "#C7D0E0")!,
        currentLineHighlight: RGBAColor(hex: "#1C2029")!,
        selection: RGBAColor(hex: "#2B4C7E8C")!,
        cursor: RGBAColor(hex: "#58A6FF")!
    )

    public static let axiomLight = EditorTheme(
        name: "axiom-light",
        isDark: false,
        background: RGBAColor(hex: "#FAFBFD")!,
        foreground: RGBAColor(hex: "#1D222B")!,
        gutterBackground: RGBAColor(hex: "#F2F4F8")!,
        gutterSeparator: RGBAColor(hex: "#DCE1EA")!,
        lineNumber: RGBAColor(hex: "#8D96A8")!,
        activeLineNumber: RGBAColor(hex: "#2B3240")!,
        currentLineHighlight: RGBAColor(hex: "#EDF1F8")!,
        selection: RGBAColor(hex: "#3B82F647")!,
        cursor: RGBAColor(hex: "#0969DA")!
    )

    public func color(for kind: SyntaxTokenKind) -> RGBAColor {
        if isDark {
            switch kind {
            case .plain:
                return foreground
            case .keyword:
                return RGBAColor(hex: "#FF7B72")!
            case .type:
                return RGBAColor(hex: "#79C0FF")!
            case .function:
                return RGBAColor(hex: "#D2A8FF")!
            case .string:
                return RGBAColor(hex: "#A5D6FF")!
            case .number:
                return RGBAColor(hex: "#FFA657")!
            case .comment:
                return RGBAColor(hex: "#7D8590")!
            case .preprocessor:
                return RGBAColor(hex: "#F778BA")!
            case .operator:
                return RGBAColor(hex: "#C9D1D9")!
            case .attribute:
                return RGBAColor(hex: "#E3B341")!
            case .register:
                return RGBAColor(hex: "#56D364")!
            case .instruction:
                return RGBAColor(hex: "#FF7B72")!
            case .label:
                return RGBAColor(hex: "#F0883E")!
            }
        } else {
            switch kind {
            case .plain:
                return foreground
            case .keyword:
                return RGBAColor(hex: "#CF222E")!
            case .type:
                return RGBAColor(hex: "#0550AE")!
            case .function:
                return RGBAColor(hex: "#8250DF")!
            case .string:
                return RGBAColor(hex: "#0A3069")!
            case .number:
                return RGBAColor(hex: "#BC4C00")!
            case .comment:
                return RGBAColor(hex: "#6E7781")!
            case .preprocessor:
                return RGBAColor(hex: "#BF3989")!
            case .operator:
                return RGBAColor(hex: "#24292F")!
            case .attribute:
                return RGBAColor(hex: "#9A6700")!
            case .register:
                return RGBAColor(hex: "#116329")!
            case .instruction:
                return RGBAColor(hex: "#CF222E")!
            case .label:
                return RGBAColor(hex: "#953800")!
            }
        }
    }

    public static func named(_ name: String) -> EditorTheme {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "axiom-light", "axiom_light", "axiomlight", "light":
            return .axiomLight
        default:
            return .axiomDark
        }
    }
}
