import Foundation

public struct KeystrokeBinding: Sendable, Equatable, Hashable {
    public let key: String
    public let command: Bool
    public let shift: Bool
    public let option: Bool
    public let control: Bool

    public init(
        key: String,
        command: Bool = false,
        shift: Bool = false,
        option: Bool = false,
        control: Bool = false
    ) {
        self.key = Self.normalizeKey(key) ?? key.lowercased()
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    // Chords use `+` as separator; a trailing `++` (e.g. `Cmd++`) represents a literal `+` key.
    public static func parse(_ chord: String) -> KeystrokeBinding? {
        let trimmed = chord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let modifierTokens: [String]
        let rawKeyToken: String

        if trimmed == "+" {
            modifierTokens = []
            rawKeyToken = "+"
        } else if trimmed.hasSuffix("++") {
            let prefix = String(trimmed.dropLast(2))
            if prefix.isEmpty {
                return nil
            }
            modifierTokens = prefix
                .split(separator: "+", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            rawKeyToken = "+"
        } else {
            let parts = trimmed
                .split(separator: "+", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard let last = parts.last, !last.isEmpty else {
                return nil
            }
            modifierTokens = Array(parts.dropLast())
            rawKeyToken = last
        }

        var command = false
        var shift = false
        var option = false
        var control = false

        for token in modifierTokens {
            guard !token.isEmpty else { return nil }
            switch token.lowercased() {
            case "cmd", "command", "super", "meta", "⌘":
                command = true
            case "shift", "⇧":
                shift = true
            case "option", "opt", "alt", "⌥":
                option = true
            case "ctrl", "control", "⌃":
                control = true
            default:
                return nil
            }
        }

        guard let normalizedKey = normalizeKey(rawKeyToken) else {
            return nil
        }

        return KeystrokeBinding(
            key: normalizedKey,
            command: command,
            shift: shift,
            option: option,
            control: control
        )
    }

    public var displayString: String {
        var result = ""
        if control { result.append("⌃") }
        if option { result.append("⌥") }
        if shift { result.append("⇧") }
        if command { result.append("⌘") }
        result.append(Self.displayKey(for: key))
        return result
    }

    public var chordString: String {
        var parts: [String] = []
        if command { parts.append("Cmd") }
        if control { parts.append("Ctrl") }
        if option { parts.append("Option") }
        if shift { parts.append("Shift") }
        parts.append(Self.chordKey(for: key))
        return parts.joined(separator: "+")
    }

    private static func normalizeKey(_ raw: String) -> String? {
        let lower = raw.lowercased()
        switch lower {
        case "", "cmd", "command", "super", "meta", "⌘",
             "shift", "⇧",
             "option", "opt", "alt", "⌥",
             "ctrl", "control", "⌃":
            return nil
        case "return", "enter", "cr":
            return "return"
        case "escape", "esc":
            return "escape"
        case "tab":
            return "tab"
        case "space", "spacebar":
            return "space"
        case "backspace", "delete":
            return "backspace"
        case "forwarddelete", "del":
            return "delete"
        case "up", "arrowup":
            return "up"
        case "down", "arrowdown":
            return "down"
        case "left", "arrowleft":
            return "left"
        case "right", "arrowright":
            return "right"
        case "home":
            return "home"
        case "end":
            return "end"
        case "pageup", "pgup":
            return "pageup"
        case "pagedown", "pgdn":
            return "pagedown"
        case "plus":
            return "+"
        case "minus":
            return "-"
        default:
            if isFunctionKey(lower) {
                return lower
            }
            if lower.count == 1, let scalar = lower.unicodeScalars.first, !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                return lower
            }
            return nil
        }
    }

    private static func isFunctionKey(_ lower: String) -> Bool {
        guard lower.hasPrefix("f"), lower.count >= 2, lower.count <= 3 else {
            return false
        }
        guard let number = Int(lower.dropFirst()), (1...20).contains(number) else {
            return false
        }
        return "f\(number)" == lower
    }

    private static func displayKey(for key: String) -> String {
        switch key {
        case "return": return "↩"
        case "escape": return "⎋"
        case "tab": return "⇥"
        case "space": return "␣"
        case "backspace": return "⌫"
        case "delete": return "⌦"
        case "up": return "↑"
        case "down": return "↓"
        case "left": return "←"
        case "right": return "→"
        case "home": return "↖"
        case "end": return "↘"
        case "pageup": return "⇞"
        case "pagedown": return "⇟"
        default:
            return key.uppercased()
        }
    }

    private static func chordKey(for key: String) -> String {
        switch key {
        case "return": return "Return"
        case "escape": return "Escape"
        case "tab": return "Tab"
        case "space": return "Space"
        case "backspace": return "Backspace"
        case "delete": return "Delete"
        case "up": return "Up"
        case "down": return "Down"
        case "left": return "Left"
        case "right": return "Right"
        case "home": return "Home"
        case "end": return "End"
        case "pageup": return "PageUp"
        case "pagedown": return "PageDown"
        default:
            return key.utf8.allSatisfy { $0 < 128 } ? key.uppercased() : key
        }
    }
}

public struct KeymapConfig: Sendable, Equatable {
    public var bindingsByCommandID: [String: KeystrokeBinding]

    public static let empty = KeymapConfig()

    public static var defaultKeymapURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/axiom/keymap.toml")
    }

    public init(bindingsByCommandID: [String: KeystrokeBinding] = [:]) {
        self.bindingsByCommandID = bindingsByCommandID
    }

    public static func load(fromTOML toml: String) -> KeymapConfig {
        guard let root = try? TOMLParser.parse(toml) else {
            return KeymapConfig()
        }

        let sourceTable: [String: TOMLValue]
        if let bindingsTable = root["bindings"]?.tableValue {
            sourceTable = bindingsTable
        } else {
            sourceTable = root
        }

        var bindings: [String: KeystrokeBinding] = [:]
        collectBindings(from: sourceTable, prefix: "", into: &bindings)
        return KeymapConfig(bindingsByCommandID: bindings)
    }

    public static func loadFromDisk(at url: URL = defaultKeymapURL) -> KeymapConfig {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return KeymapConfig()
        }
        return load(fromTOML: contents)
    }

    public func serializedTOML() -> String {
        var lines = ["[bindings]"]
        for commandID in bindingsByCommandID.keys.sorted() {
            guard !commandID.isEmpty, let binding = bindingsByCommandID[commandID] else {
                continue
            }
            let key = Self.formatTOMLKey(commandID)
            let value = Self.escapeTOMLString(binding.chordString)
            lines.append("\(key) = \(value)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func collectBindings(
        from table: [String: TOMLValue],
        prefix: String,
        into output: inout [String: KeystrokeBinding]
    ) {
        for key in table.keys.sorted() {
            guard let value = table[key] else { continue }
            let fullKey = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let chord = value.stringValue {
                if let parsed = KeystrokeBinding.parse(chord) {
                    output[fullKey] = parsed
                }
            } else if let nested = value.tableValue {
                collectBindings(from: nested, prefix: fullKey, into: &output)
            }
        }
    }

    private static func formatTOMLKey(_ key: String) -> String {
        let isBare = !key.isEmpty && key.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x2D
                || v == 0x5F
        }
        return isBare ? key : escapeTOMLString(key)
    }

    private static func escapeTOMLString(_ value: String) -> String {
        var escaped = "\""
        escaped.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\u{08}": escaped.append("\\b")
            case "\t": escaped.append("\\t")
            case "\n": escaped.append("\\n")
            case "\u{0C}": escaped.append("\\f")
            case "\r": escaped.append("\\r")
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    let hex = String(scalar.value, radix: 16, uppercase: true)
                    let padding = String(repeating: "0", count: max(0, 4 - hex.count))
                    escaped.append("\\u\(padding)\(hex)")
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        escaped.append("\"")
        return escaped
    }
}
