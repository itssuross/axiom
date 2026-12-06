import Foundation

public struct ANSIVTParser: Sendable {
    private enum State: Sendable {
        case ground
        case escape
        case escapeIntermediate
        case ignoredString
        case ignoredStringEscape
        case csi
        case osc
        case oscEscape
    }

    public private(set) var title: String?
    public private(set) var bracketedPasteEnabled: Bool

    private var replies = Data()
    private var state: State
    private var utf8Buffer: [UInt8]
    private var utf8ExpectedLength: Int
    private var csiPrivateMarker: UInt8?
    private var csiParams: [UInt8]
    private var csiIntermediates: [UInt8]
    private var oscPayload: [UInt8]

    private static let maxCSILength = 256
    private static let maxOSCLength = 4_096
    private static let replacementScalar = Unicode.Scalar(0xFFFD)!

    public init() {
        self.title = nil
        self.bracketedPasteEnabled = false
        self.state = .ground
        self.utf8Buffer = []
        self.utf8ExpectedLength = 0
        self.csiPrivateMarker = nil
        self.csiParams = []
        self.csiIntermediates = []
        self.oscPayload = []
    }

    @discardableResult
    public mutating func feed(_ data: Data, into grid: inout TerminalGrid) -> Data {
        data.withUnsafeBytes { rawBuffer in
            feed(rawBuffer, into: &grid)
        }
    }

    @discardableResult
    public mutating func feed(_ bytes: UnsafeRawBufferPointer, into grid: inout TerminalGrid) -> Data {
        for byte in bytes {
            processByte(byte, into: &grid)
        }
        defer { replies = Data() }
        return replies
    }

    private mutating func processByte(_ byte: UInt8, into grid: inout TerminalGrid) {
        switch state {
        case .ground:
            processGroundByte(byte, into: &grid)
        case .escape:
            processEscapeByte(byte, into: &grid)
        case .escapeIntermediate:
            switch byte {
            case 0x20...0x2F, 0x7F:
                break
            case 0x1B:
                state = .escape
            case 0x18, 0x1A:
                state = .ground
            case 0..<0x20:
                handleC0Control(byte, into: &grid)
            default:
                state = .ground
            }
        case .ignoredString, .ignoredStringEscape:
            if byte == 0x18 || byte == 0x1A || (state == .ignoredStringEscape && byte == 0x5C) {
                state = .ground
            } else {
                state = byte == 0x1B ? .ignoredStringEscape : .ignoredString
            }
        case .csi:
            processCSIByte(byte, into: &grid)
        case .osc, .oscEscape:
            if byte == 0x18 || byte == 0x1A {
                oscPayload.removeAll(keepingCapacity: true)
                state = .ground
            } else if state == .osc {
                processOSCByte(byte, into: &grid)
            } else if byte == 0x5C {
                dispatchOSC(into: &grid)
                state = .ground
            } else {
                oscPayload.removeAll(keepingCapacity: true)
                state = .escape
                processEscapeByte(byte, into: &grid)
            }
        }
    }

    private mutating func processGroundByte(_ byte: UInt8, into grid: inout TerminalGrid) {
        if utf8ExpectedLength > 0 {
            if isValidUTF8Continuation(byte) {
                utf8Buffer.append(byte)
                if utf8Buffer.count == utf8ExpectedLength {
                    if let scalar = decodeUTF8(utf8Buffer) {
                        grid.putScalar(scalar)
                    } else {
                        grid.putScalar(Self.replacementScalar)
                    }
                    utf8Buffer.removeAll(keepingCapacity: true)
                    utf8ExpectedLength = 0
                }
                return
            } else {
                grid.putScalar(Self.replacementScalar)
                utf8Buffer.removeAll(keepingCapacity: true)
                utf8ExpectedLength = 0
            }
        }

        if byte < 0x20 {
            handleC0Control(byte, into: &grid)
            return
        }

        if byte < 0x7F {
            grid.putScalar(Unicode.Scalar(byte))
            return
        }

        if byte == 0x7F {
            return
        }

        if byte >= 0xC2 && byte <= 0xDF {
            utf8Buffer = [byte]
            utf8ExpectedLength = 2
        } else if byte >= 0xE0 && byte <= 0xEF {
            utf8Buffer = [byte]
            utf8ExpectedLength = 3
        } else if byte >= 0xF0 && byte <= 0xF4 {
            utf8Buffer = [byte]
            utf8ExpectedLength = 4
        } else {
            grid.putScalar(Self.replacementScalar)
        }
    }

    private func isValidUTF8Continuation(_ byte: UInt8) -> Bool {
        guard (byte & 0xC0) == 0x80 else {
            return false
        }
        if utf8Buffer.count == 1 {
            let lead = utf8Buffer[0]
            if lead == 0xE0 && byte < 0xA0 {
                return false
            }
            if lead == 0xED && byte >= 0xA0 {
                return false
            }
            if lead == 0xF0 && byte < 0x90 {
                return false
            }
            if lead == 0xF4 && byte >= 0x90 {
                return false
            }
        }
        return true
    }

    private func decodeUTF8(_ bytes: [UInt8]) -> Unicode.Scalar? {
        let codePoint: UInt32
        switch bytes.count {
        case 2:
            codePoint = (UInt32(bytes[0] & 0x1F) << 6) | UInt32(bytes[1] & 0x3F)
        case 3:
            codePoint = (UInt32(bytes[0] & 0x0F) << 12)
                | (UInt32(bytes[1] & 0x3F) << 6)
                | UInt32(bytes[2] & 0x3F)
        case 4:
            codePoint = (UInt32(bytes[0] & 0x07) << 18)
                | (UInt32(bytes[1] & 0x3F) << 12)
                | (UInt32(bytes[2] & 0x3F) << 6)
                | UInt32(bytes[3] & 0x3F)
        default:
            return nil
        }
        return Unicode.Scalar(codePoint)
    }

    private mutating func handleC0Control(_ byte: UInt8, into grid: inout TerminalGrid) {
        switch byte {
        case 0x07:
            break
        case 0x08:
            grid.backspace()
        case 0x09:
            grid.tab()
        case 0x0A, 0x0B, 0x0C:
            grid.newline()
        case 0x0D:
            grid.carriageReturn()
        case 0x1B:
            state = .escape
        default:
            break
        }
    }

    private mutating func processEscapeByte(_ byte: UInt8, into grid: inout TerminalGrid) {
        switch byte {
        case 0x5B: // '['
            csiPrivateMarker = nil
            csiParams.removeAll(keepingCapacity: true)
            csiIntermediates.removeAll(keepingCapacity: true)
            state = .csi
        case 0x5D: // ']'
            oscPayload.removeAll(keepingCapacity: true)
            state = .osc
        case 0x50, 0x58, 0x5E, 0x5F:
            state = .ignoredString
        case 0x20...0x2F:
            state = .escapeIntermediate
        case 0x37: // '7' DECSC
            grid.saveCursor()
            state = .ground
        case 0x38: // '8' DECRC
            grid.restoreCursor()
            state = .ground
        case 0x44: // 'D' IND
            grid.newline()
            state = .ground
        case 0x45: // 'E' NEL
            grid.carriageReturn()
            grid.newline()
            state = .ground
        case 0x4D: // 'M' RI
            grid.reverseIndex()
            state = .ground
        case 0x63: // 'c' RIS
            grid.reset()
            title = nil
            bracketedPasteEnabled = false
            state = .ground
        case 0x1B:
            state = .escape
        default:
            state = .ground
        }
    }

    private mutating func processCSIByte(_ byte: UInt8, into grid: inout TerminalGrid) {
        if byte == 0x1B {
            state = .escape
            return
        }
        if byte == 0x18 || byte == 0x1A {
            state = .ground
            return
        }
        if byte < 0x20 {
            handleC0Control(byte, into: &grid)
            return
        }
        if byte >= 0x30 && byte <= 0x3F {
            if csiParams.isEmpty && csiPrivateMarker == nil && (0x3C...0x3F).contains(byte) {
                csiPrivateMarker = byte
            } else if csiParams.count < Self.maxCSILength {
                csiParams.append(byte)
            }
            return
        }
        if byte >= 0x20 && byte <= 0x2F {
            if csiIntermediates.count < 16 {
                csiIntermediates.append(byte)
            }
            return
        }
        if byte >= 0x40 && byte <= 0x7E {
            dispatchCSI(finalByte: byte, into: &grid)
            state = .ground
            return
        }
        state = .ground
    }

    private mutating func processOSCByte(_ byte: UInt8, into grid: inout TerminalGrid) {
        if byte == 0x07 {
            dispatchOSC(into: &grid)
            state = .ground
            return
        }
        if byte == 0x1B {
            state = .oscEscape
            return
        }
        if oscPayload.count < Self.maxOSCLength {
            oscPayload.append(byte)
        }
    }

    private mutating func dispatchOSC(into grid: inout TerminalGrid) {
        defer { oscPayload.removeAll(keepingCapacity: true) }
        guard let semicolonIndex = oscPayload.firstIndex(of: 0x3B) else {
            return
        }
        let commandBytes = oscPayload[..<semicolonIndex]
        let command = String(decoding: commandBytes, as: UTF8.self)
        let payloadStart = oscPayload.index(after: semicolonIndex)
        let remainder = oscPayload[payloadStart...]

        switch command {
        case "0", "2":
            title = String(decoding: remainder, as: UTF8.self)
        case "8":
            // OSC 8 format: ESC ] 8 ; params ; uri ST
            guard let secondSemicolon = remainder.firstIndex(of: 0x3B) else {
                return
            }
            let uriStart = remainder.index(after: secondSemicolon)
            let uri = String(decoding: remainder[uriStart...], as: UTF8.self)
            grid.setActiveHyperlink(uri.isEmpty ? nil : uri)
        case "133":
            // OSC 133 semantic prompt marks: A (prompt start), B (command start), C (executed), D (finished).
            let subPayload = String(decoding: remainder, as: UTF8.self)
            let markerToken = subPayload.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first
            switch markerToken {
            case "A":
                grid.recordPromptMark(.promptStart)
            case "B":
                grid.recordPromptMark(.commandStart)
            case "C":
                grid.recordPromptMark(.commandExecuted)
            case "D":
                grid.recordPromptMark(.commandFinished)
            default:
                break
            }
        default:
            break
        }
    }

    private mutating func dispatchCSI(finalByte: UInt8, into grid: inout TerminalGrid) {
        let paramString = String(decoding: csiParams, as: UTF8.self)

        guard csiIntermediates.isEmpty else { return }
        if finalByte == 0x6E, paramString == "6", csiPrivateMarker == nil || csiPrivateMarker == 0x3F {
            let marker = csiPrivateMarker == nil ? "" : "?"
            replies.append(contentsOf: "\u{1B}[\(marker)\(grid.cursor.row + 1);\(grid.cursor.column + 1)R".utf8)
            return
        }
        if let marker = csiPrivateMarker {
            if marker == 0x3E, finalByte == 0x63, paramString.isEmpty || paramString == "0" {
                replies.append(contentsOf: "\u{1B}[>0;0;0c".utf8)
            }
            if marker == 0x3F && (finalByte == 0x68 || finalByte == 0x6C) {
                let enabled = finalByte == 0x68
                for mode in parseIntParams(paramString) {
                    switch mode {
                    case 25:
                        grid.cursor.isVisible = enabled
                    case 47, 1047:
                        grid.useAlternateScreen(enabled: enabled)
                    case 1049:
                        if enabled {
                            grid.saveCursor()
                            grid.useAlternateScreen(enabled: true)
                        } else {
                            grid.useAlternateScreen(enabled: false)
                            grid.restoreCursor()
                        }
                    case 2004:
                        bracketedPasteEnabled = enabled
                    default:
                        break
                    }
                }
            }
            return
        }

        switch finalByte {
        case 0x63 where paramString.isEmpty || paramString == "0":
            replies.append(contentsOf: "\u{1B}[?1;2c".utf8)
        case 0x6E where paramString == "5":
            replies.append(contentsOf: "\u{1B}[0n".utf8)
        case 0x41: // 'A' CUU
            grid.moveCursorRelative(dRow: -positiveParam(paramString, index: 0, defaultValue: 1), dColumn: 0)
        case 0x42: // 'B' CUD
            grid.moveCursorRelative(dRow: positiveParam(paramString, index: 0, defaultValue: 1), dColumn: 0)
        case 0x43: // 'C' CUF
            grid.moveCursorRelative(dRow: 0, dColumn: positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x44: // 'D' CUB
            grid.moveCursorRelative(dRow: 0, dColumn: -positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x45: // 'E' CNL
            let delta = positiveParam(paramString, index: 0, defaultValue: 1)
            grid.moveCursor(row: grid.cursor.row + delta, column: 0)
        case 0x46: // 'F' CPL
            let delta = positiveParam(paramString, index: 0, defaultValue: 1)
            grid.moveCursor(row: grid.cursor.row - delta, column: 0)
        case 0x47: // 'G' CHA
            let col = positiveParam(paramString, index: 0, defaultValue: 1) - 1
            grid.moveCursor(row: grid.cursor.row, column: col)
        case 0x48, 0x66: // 'H', 'f' CUP / HVP
            let row = positiveParam(paramString, index: 0, defaultValue: 1) - 1
            let col = positiveParam(paramString, index: 1, defaultValue: 1) - 1
            grid.moveCursor(row: row, column: col)
        case 0x4A: // 'J' ED
            let mode = rawParam(paramString, index: 0, defaultValue: 0)
            grid.eraseInDisplay(mode: mode)
        case 0x4B: // 'K' EL
            let mode = rawParam(paramString, index: 0, defaultValue: 0)
            grid.eraseInLine(mode: mode)
        case 0x4C: // 'L' IL
            grid.insertLines(positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x4D: // 'M' DL
            grid.deleteLines(positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x50: // 'P' DCH
            grid.deleteCharacters(positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x40: // '@' ICH
            grid.insertCharacters(positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x53: // 'S' SU
            grid.scrollUp(lines: positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x54: // 'T' SD
            grid.scrollDown(lines: positiveParam(paramString, index: 0, defaultValue: 1))
        case 0x64: // 'd' VPA
            let row = positiveParam(paramString, index: 0, defaultValue: 1) - 1
            grid.moveCursor(row: row, column: grid.cursor.column)
        case 0x72: // 'r' DECSTBM
            let top = positiveParam(paramString, index: 0, defaultValue: 1) - 1
            let bottom = positiveParam(paramString, index: 1, defaultValue: grid.rows)
            grid.setScrollRegion(top: top, bottom: bottom)
        case 0x73: // 's' SCOSC
            grid.saveCursor()
        case 0x75: // 'u' SCORC
            grid.restoreCursor()
        case 0x6D: // 'm' SGR
            applySGR(paramString, to: &grid)
        default:
            break
        }
    }

    private func applySGR(_ paramString: String, to grid: inout TerminalGrid) {
        if paramString.isEmpty {
            grid.resetStyle()
            return
        }

        let tokens = paramString.split(separator: ";", omittingEmptySubsequences: false)
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            if token.contains(":") {
                applyColonSGR(token, to: &grid)
                i += 1
                continue
            }

            let code = token.isEmpty ? 0 : (Int(token) ?? -1)
            switch code {
            case 0:
                grid.resetStyle()
            case 1:
                grid.currentAttributes.insert(.bold)
            case 2:
                grid.currentAttributes.insert(.dim)
            case 3:
                grid.currentAttributes.insert(.italic)
            case 4:
                grid.currentAttributes.insert(.underline)
            case 7:
                grid.currentAttributes.insert(.inverse)
            case 22:
                grid.currentAttributes.remove([.bold, .dim])
            case 23:
                grid.currentAttributes.remove(.italic)
            case 24:
                grid.currentAttributes.remove(.underline)
            case 27:
                grid.currentAttributes.remove(.inverse)
            case 30...37:
                grid.currentForeground = .ansi(UInt8(code - 30))
            case 38, 48:
                let isForeground = code == 38
                if i + 1 < tokens.count {
                    let mode = Int(tokens[i + 1]) ?? -1
                    if mode == 5, i + 2 < tokens.count {
                        let colorIndex = UInt8(clamping: Int(tokens[i + 2]) ?? 0)
                        if isForeground {
                            grid.currentForeground = .indexed(colorIndex)
                        } else {
                            grid.currentBackground = .indexed(colorIndex)
                        }
                        i += 2
                    } else if mode == 2, i + 4 < tokens.count {
                        let r = UInt8(clamping: Int(tokens[i + 2]) ?? 0)
                        let g = UInt8(clamping: Int(tokens[i + 3]) ?? 0)
                        let b = UInt8(clamping: Int(tokens[i + 4]) ?? 0)
                        if isForeground {
                            grid.currentForeground = .rgb(r, g, b)
                        } else {
                            grid.currentBackground = .rgb(r, g, b)
                        }
                        i += 4
                    }
                }
            case 39:
                grid.currentForeground = .defaultForeground
            case 40...47:
                grid.currentBackground = .ansi(UInt8(code - 40))
            case 49:
                grid.currentBackground = .defaultBackground
            case 90...97:
                grid.currentForeground = .ansi(UInt8(code - 90 + 8))
            case 100...107:
                grid.currentBackground = .ansi(UInt8(code - 100 + 8))
            default:
                break
            }
            i += 1
        }
    }

    private func applyColonSGR(_ token: Substring, to grid: inout TerminalGrid) {
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3, let lead = Int(parts[0]), lead == 38 || lead == 48 else {
            return
        }
        let isForeground = lead == 38
        guard let mode = Int(parts[1]) else {
            return
        }
        if mode == 5 {
            let colorIndex = UInt8(clamping: Int(parts[2]) ?? 0)
            if isForeground {
                grid.currentForeground = .indexed(colorIndex)
            } else {
                grid.currentBackground = .indexed(colorIndex)
            }
        } else if mode == 2 {
            // ITU T.416 allows an optional colorspace ID subparameter before R:G:B.
            let rgbOffset = parts.count >= 6 ? 3 : 2
            guard parts.count >= rgbOffset + 3 else {
                return
            }
            let r = UInt8(clamping: Int(parts[rgbOffset]) ?? 0)
            let g = UInt8(clamping: Int(parts[rgbOffset + 1]) ?? 0)
            let b = UInt8(clamping: Int(parts[rgbOffset + 2]) ?? 0)
            if isForeground {
                grid.currentForeground = .rgb(r, g, b)
            } else {
                grid.currentBackground = .rgb(r, g, b)
            }
        }
    }

    private func parseIntParams(_ paramString: String) -> [Int] {
        guard !paramString.isEmpty else {
            return []
        }
        return paramString.split(separator: ";", omittingEmptySubsequences: false).compactMap { part in
            part.isEmpty ? 0 : Int(part)
        }
    }

    private func rawParam(_ paramString: String, index: Int, defaultValue: Int) -> Int {
        guard !paramString.isEmpty else {
            return defaultValue
        }
        let parts = paramString.split(separator: ";", omittingEmptySubsequences: false)
        guard index < parts.count, !parts[index].isEmpty, let value = Int(parts[index]) else {
            return defaultValue
        }
        return value
    }

    private func positiveParam(_ paramString: String, index: Int, defaultValue: Int) -> Int {
        let value = rawParam(paramString, index: index, defaultValue: defaultValue)
        return value <= 0 ? defaultValue : value
    }
}
