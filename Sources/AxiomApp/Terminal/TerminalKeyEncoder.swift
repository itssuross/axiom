import AppKit
import Foundation

public struct TerminalKeyEncoder: Sendable {
    private static let bracketedPasteStart = "\u{1B}[200~"
    private static let bracketedPasteEnd = "\u{1B}[201~"

    public static func encodeKey(
        keyCode: UInt16,
        characters: String?,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Data? {
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            return nil
        }

        if let special = encodeSpecialKey(keyCode: keyCode, modifierFlags: flags) {
            return special
        }

        if flags.contains(.control) {
            if let control = encodeControlKey(
                charactersIgnoringModifiers: charactersIgnoringModifiers,
                characters: characters
            ) {
                return control
            }
        }

        if flags.contains(.option), !flags.contains(.control) {
            let base = charactersIgnoringModifiers ?? characters
            if let base, !base.isEmpty, isPrintable(base) {
                return Data("\u{1B}\(base)".utf8)
            }
        }

        guard let characters, !characters.isEmpty, !isPrivateUseFunctionKey(characters) else {
            return nil
        }
        return Data(characters.utf8)
    }

    public static func encodePaste(_ text: String, bracketedPasteEnabled: Bool) -> Data {
        guard bracketedPasteEnabled else {
            return Data(text.utf8)
        }
        // Strip closing bracketed-paste sequences so pasted text cannot prematurely exit paste mode.
        let sanitized = text.replacingOccurrences(of: bracketedPasteEnd, with: "")
        return Data((bracketedPasteStart + sanitized + bracketedPasteEnd).utf8)
    }

    private static func encodeSpecialKey(
        keyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Data? {
        switch keyCode {
        case 36, 76:
            return Data([0x0D])
        case 48:
            return modifierFlags.contains(.shift) ? Data("\u{1B}[Z".utf8) : Data([0x09])
        case 51:
            return modifierFlags.contains(.option) ? Data([0x1B, 0x7F]) : Data([0x7F])
        case 53:
            return Data([0x1B])
        case 117:
            return Data("\u{1B}[3~".utf8)
        case 126:
            return Data("\u{1B}[A".utf8)
        case 125:
            return Data("\u{1B}[B".utf8)
        case 124:
            return Data("\u{1B}[C".utf8)
        case 123:
            return Data("\u{1B}[D".utf8)
        case 115:
            return Data("\u{1B}[H".utf8)
        case 119:
            return Data("\u{1B}[F".utf8)
        case 116:
            return Data("\u{1B}[5~".utf8)
        case 121:
            return Data("\u{1B}[6~".utf8)
        case 122:
            return Data("\u{1B}OP".utf8)
        case 120:
            return Data("\u{1B}OQ".utf8)
        case 99:
            return Data("\u{1B}OR".utf8)
        case 118:
            return Data("\u{1B}OS".utf8)
        case 96:
            return Data("\u{1B}[15~".utf8)
        case 97:
            return Data("\u{1B}[17~".utf8)
        case 98:
            return Data("\u{1B}[18~".utf8)
        case 100:
            return Data("\u{1B}[19~".utf8)
        case 101:
            return Data("\u{1B}[20~".utf8)
        case 109:
            return Data("\u{1B}[21~".utf8)
        case 103:
            return Data("\u{1B}[23~".utf8)
        case 111:
            return Data("\u{1B}[24~".utf8)
        default:
            return nil
        }
    }

    private static func encodeControlKey(
        charactersIgnoringModifiers: String?,
        characters: String?
    ) -> Data? {
        let source = (charactersIgnoringModifiers?.isEmpty == false ? charactersIgnoringModifiers : characters)
        guard let scalar = source?.unicodeScalars.first else {
            return nil
        }
        let value = scalar.value
        switch value {
        case 0x61...0x7A:
            return Data([UInt8(value - 0x60)])
        case 0x41...0x5A:
            return Data([UInt8(value - 0x40)])
        case 0x5B: // '['
            return Data([0x1B])
        case 0x5C: // '\'
            return Data([0x1C])
        case 0x5D: // ']'
            return Data([0x1D])
        case 0x5E, 0x36: // '^' or '6'
            return Data([0x1E])
        case 0x5F, 0x2D: // '_' or '-'
            return Data([0x1F])
        default:
            return nil
        }
    }

    private static func isPrintable(_ string: String) -> Bool {
        guard let scalar = string.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        return v >= 0x20 && v != 0x7F && !(v >= 0xF700 && v <= 0xF8FF)
    }

    private static func isPrivateUseFunctionKey(_ string: String) -> Bool {
        guard let scalar = string.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        return v >= 0xF700 && v <= 0xF8FF
    }
}
