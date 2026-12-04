internal enum AssemblyScanner {
    static func scanLine(
        _ line: String,
        state: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        scanBytes(line.utf8.span, state: state)
    }

    private static func scanBytes(
        _ bytes: Span<UInt8>,
        state initialState: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        let count = bytes.count
        var state = initialState
        var tokens: [SyntaxToken] = []
        var i = 0
        var atStatementStart = true

        if state.blockCommentDepth > 0 {
            let start = i
            while i < count {
                if i + 1 < count && bytes[i] == 0x2A && bytes[i + 1] == 0x2F {
                    state.blockCommentDepth = 0
                    i += 2
                    break
                }
                i += 1
            }
            if i > start {
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .comment))
            }
        }

        while i < count {
            let b = bytes[i]

            if b == 0x20 || b == 0x09 || b == 0x0D {
                i += 1
                continue
            }

            // Line comment: ';' or '//'
            if b == 0x3B || (b == 0x2F && i + 1 < count && bytes[i + 1] == 0x2F) {
                tokens.append(SyntaxToken(byteRange: i..<count, kind: .comment))
                return (tokens, state)
            }

            // Block comment: /* ... */
            if b == 0x2F && i + 1 < count && bytes[i + 1] == 0x2A {
                let start = i
                i += 2
                state.blockCommentDepth = 1
                while i < count {
                    if i + 1 < count && bytes[i] == 0x2A && bytes[i + 1] == 0x2F {
                        state.blockCommentDepth = 0
                        i += 2
                        break
                    }
                    i += 1
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .comment))
                continue
            }

            // Quoted string literal
            if b == 0x22 {
                let start = i
                i += 1
                while i < count {
                    if bytes[i] == 0x5C {
                        i = min(count, i + 2)
                    } else if bytes[i] == 0x22 {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                atStatementStart = false
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                continue
            }

            // Immediate literal: #0x10, #-16, #42
            if b == 0x23 {
                let start = i
                i += 1
                if i < count && (bytes[i] == 0x2D || bytes[i] == 0x2B) {
                    i += 1
                }
                if i < count && isASCIIDigit(bytes[i]) {
                    i = scanNumber(bytes, from: i)
                    atStatementStart = false
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .number))
                    continue
                }
                i = start + 1
                atStatementStart = false
                continue
            }

            // Assembler directive (.global, .text, ...) or local label (.Lloop:)
            if b == 0x2E && i + 1 < count && isIdentStart(bytes[i + 1]) {
                let start = i
                i += 1
                while i < count && isIdentContinue(bytes[i]) {
                    i += 1
                }
                if atStatementStart && i < count && bytes[i] == 0x3A {
                    i += 1
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .label))
                    continue
                }
                let word = lowercasedASCII(bytes, range: start..<i)
                atStatementStart = false
                if directives.contains(word) {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .preprocessor))
                }
                continue
            }

            // Numeric literal or numeric local label (1:)
            if isASCIIDigit(b) {
                let start = i
                let numEnd = scanNumber(bytes, from: i)
                if atStatementStart && numEnd < count && bytes[numEnd] == 0x3A {
                    i = numEnd + 1
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .label))
                    continue
                }
                i = numEnd
                atStatementStart = false
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .number))
                continue
            }

            // Identifier: label, register, or instruction mnemonic
            if isIdentStart(b) {
                let start = i
                i += 1
                while i < count && isIdentContinue(bytes[i]) {
                    i += 1
                }

                // Condition-suffixed branch mnemonic such as b.eq, b.ne, b.lt
                if i < count && bytes[i] == 0x2E && i + 1 < count && isASCIIAlpha(bytes[i + 1]) {
                    var dotEnd = i + 1
                    while dotEnd < count && isIdentContinue(bytes[dotEnd]) {
                        dotEnd += 1
                    }
                    let combined = lowercasedASCII(bytes, range: start..<dotEnd)
                    if isBranchWithCondition(combined) {
                        i = dotEnd
                        atStatementStart = false
                        tokens.append(SyntaxToken(byteRange: start..<i, kind: .instruction))
                        continue
                    }
                }

                if atStatementStart && i < count && bytes[i] == 0x3A {
                    i += 1
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .label))
                    continue
                }

                let word = lowercasedASCII(bytes, range: start..<i)
                atStatementStart = false

                if isRegister(word) {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .register))
                } else if instructions.contains(word) {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .instruction))
                }
                continue
            }

            // Operators / punctuation
            if b == 0x2B || b == 0x2D || b == 0x21 || b == 0x3D {
                tokens.append(SyntaxToken(byteRange: i..<(i + 1), kind: .operator))
                atStatementStart = false
                i += 1
                continue
            }

            i += 1
        }

        return (tokens, state)
    }

    private static func scanNumber(_ bytes: Span<UInt8>, from start: Int) -> Int {
        let count = bytes.count
        var i = start
        if bytes[i] == 0x30 && i + 1 < count {
            let next = bytes[i + 1]
            if next == 0x78 || next == 0x58 {
                i += 2
                while i < count && (isHexDigit(bytes[i]) || bytes[i] == 0x5F) {
                    i += 1
                }
                return i
            } else if next == 0x62 || next == 0x42 {
                i += 2
                while i < count && (bytes[i] == 0x30 || bytes[i] == 0x31 || bytes[i] == 0x5F) {
                    i += 1
                }
                return i
            } else if next == 0x6F || next == 0x4F {
                i += 2
                while i < count && ((bytes[i] >= 0x30 && bytes[i] <= 0x37) || bytes[i] == 0x5F) {
                    i += 1
                }
                return i
            }
        }
        while i < count && (isASCIIDigit(bytes[i]) || bytes[i] == 0x5F) {
            i += 1
        }
        return i
    }

    private static func isRegister(_ word: String) -> Bool {
        if namedRegisters.contains(word) || systemRegisters.contains(word) {
            return true
        }
        let utf8 = word.utf8
        guard utf8.count >= 2 && utf8.count <= 3 else { return false }
        var idx = utf8.startIndex
        let prefix = utf8[idx]
        idx = utf8.index(after: idx)

        let maxIndex: Int
        switch prefix {
        case 0x78, 0x77: // x0-x30, w0-w30
            maxIndex = 30
        case 0x76, 0x71, 0x64, 0x73, 0x68, 0x62: // v/q/d/s/h/b 0-31
            maxIndex = 31
        default:
            return false
        }

        var value = 0
        var digitCount = 0
        while idx < utf8.endIndex {
            let d = utf8[idx]
            guard d >= 0x30 && d <= 0x39 else { return false }
            if digitCount == 1 && value == 0 {
                return false
            }
            value = value * 10 + Int(d - 0x30)
            digitCount += 1
            idx = utf8.index(after: idx)
        }
        return digitCount > 0 && value <= maxIndex
    }

    private static func isBranchWithCondition(_ word: String) -> Bool {
        guard word.hasPrefix("b.") else { return false }
        let suffix = String(word.dropFirst(2))
        return branchConditions.contains(suffix)
    }

    private static func lowercasedASCII(_ bytes: Span<UInt8>, range: Range<Int>) -> String {
        var buffer: [UInt8] = []
        buffer.reserveCapacity(range.count)
        for idx in range {
            let b = bytes[idx]
            if b >= 0x41 && b <= 0x5A {
                buffer.append(b + 32)
            } else {
                buffer.append(b)
            }
        }
        return String(decoding: buffer, as: UTF8.self)
    }

    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    private static func isHexDigit(_ b: UInt8) -> Bool {
        isASCIIDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    private static func isIdentStart(_ b: UInt8) -> Bool {
        isASCIIAlpha(b) || b == 0x5F
    }

    private static func isIdentContinue(_ b: UInt8) -> Bool {
        isIdentStart(b) || isASCIIDigit(b)
    }

    private static let directives: Set<String> = [
        ".global", ".globl", ".section", ".text", ".data", ".bss", ".align", ".balign",
        ".p2align", ".byte", ".hword", ".word", ".quad", ".xword", ".ascii", ".asciz",
        ".string", ".equ", ".set", ".macro", ".endm", ".type", ".size",
    ]

    private static let namedRegisters: Set<String> = [
        "sp", "wsp", "xzr", "wzr", "lr", "fp", "pc",
    ]

    private static let systemRegisters: Set<String> = [
        "elr_el1", "elr_el2", "elr_el3",
        "spsr_el1", "spsr_el2", "spsr_el3",
        "sctlr_el1", "sctlr_el2", "sctlr_el3",
        "tcr_el1", "tcr_el2",
        "ttbr0_el1", "ttbr1_el1",
        "vbar_el1", "vbar_el2", "vbar_el3",
        "esr_el1", "esr_el2",
        "far_el1", "far_el2",
        "mpidr_el1", "midr_el1", "mair_el1", "cpacr_el1",
        "hcr_el2", "scr_el3", "sp_el0", "sp_el1",
        "tpidr_el0", "tpidr_el1",
        "cntv_ctl_el0", "cntv_tval_el0", "cntv_cval_el0", "cntvct_el0", "cntfrq_el0",
        "cntp_ctl_el0", "cntp_tval_el0", "cntpct_el0",
        "daif", "currentel", "nzcv", "spsel", "fpcr", "fpsr",
    ]

    private static let branchConditions: Set<String> = [
        "eq", "ne", "cs", "hs", "cc", "lo", "mi", "pl",
        "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "al", "nv",
    ]

    private static let instructions: Set<String> = [
        "mov", "movz", "movk", "movn",
        "ldr", "ldrb", "ldrh", "ldp", "ldxr", "ldar",
        "str", "strb", "strh", "stp", "stxr", "stlr",
        "adr", "adrp",
        "add", "adds", "sub", "subs", "cmp", "cmn",
        "mul", "udiv", "sdiv",
        "and", "orr", "eor", "bic", "lsl", "lsr", "asr",
        "b", "bl", "br", "blr", "cbz", "cbnz", "tbz", "tbnz",
        "ret", "eret", "svc", "hvc", "smc",
        "mrs", "msr", "dsb", "dmb", "isb", "tlbi", "ic", "dc",
        "wfi", "wfe", "sev", "nop", "brk",
    ]
}
