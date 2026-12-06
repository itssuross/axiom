import AxiomCore
import Darwin
import Dispatch
import Foundation
import Synchronization

public enum PTYSessionError: Error, Sendable, Equatable {
    case forkFailed(Int32)
    case alreadyStarted
    case notRunning
}

public struct TerminalSnapshot: Sendable, Equatable {
    public let columns: Int
    public let rows: Int
    public let cells: [[TerminalCell]]
    public let cursor: TerminalCursorState
    public let scrollbackCount: Int
    public let title: String?
    public let bracketedPasteEnabled: Bool
    public let viewportScrollOffset: Int
    public let isAlternateScreen: Bool
    public let liveRow: Int
    public let hyperlinks: [UInt32: String]
    public let promptRows: [Int]

    public init(
        columns: Int,
        rows: Int,
        cells: [[TerminalCell]],
        cursor: TerminalCursorState,
        scrollbackCount: Int,
        title: String?,
        bracketedPasteEnabled: Bool,
        viewportScrollOffset: Int = 0,
        isAlternateScreen: Bool = false,
        liveRow: Int = 0,
        hyperlinks: [UInt32: String] = [:],
        promptRows: [Int] = []
    ) {
        self.columns = columns
        self.rows = rows
        self.cells = cells
        self.cursor = cursor
        self.scrollbackCount = scrollbackCount
        self.title = title
        self.bracketedPasteEnabled = bracketedPasteEnabled
        self.viewportScrollOffset = viewportScrollOffset
        self.isAlternateScreen = isAlternateScreen
        self.liveRow = liveRow
        self.hyperlinks = hyperlinks
        self.promptRows = promptRows
    }
}

public final class PTYSession: Sendable {
    private struct State {
        var grid: TerminalGrid
        var parser: ANSIVTParser
        var masterFD: Int32
        var childPID: pid_t
        var isStarted: Bool
        var isExited: Bool
        var readSource: (any DispatchSourceRead)?
        var readContinuationPending = false
        var writeSource: (any DispatchSourceWrite)?
        var pendingWrite = Data()
        var writeOffset = 0
        var foregroundGroup: pid_t = -1

        mutating func discardWrites() {
            writeSource?.cancel()
            writeSource = nil
            pendingWrite = Data()
            writeOffset = 0
        }

        var onOutput: (@Sendable () -> Void)?
        var onExit: (@Sendable (Int32) -> Void)?
        var outputNotificationPending = false
        var lastOutputNotificationUptime: UInt64 = 0
    }

    private static let outputCoalesceIntervalNanoseconds: UInt64 = 8_000_000

    private let workingDirectory: URL?
    private let executable: String?
    private let arguments: [String]?
    private let shellArgs: [String]
    private let extraEnvironment: [String: String]
    private let environment: [String: String]
    private let ioQueue: DispatchQueue
    private let state: Mutex<State>

    public var onOutput: (@Sendable () -> Void)? {
        get { state.withLock { $0.onOutput } }
        set { state.withLock { $0.onOutput = newValue } }
    }

    public var onExit: (@Sendable (Int32) -> Void)? {
        get { state.withLock { $0.onExit } }
        set { state.withLock { $0.onExit = newValue } }
    }

    public init(
        columns: Int = 80,
        rows: Int = 24,
        workingDirectory: URL? = nil,
        executable: String? = nil,
        arguments: [String]? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        shellArgs: [String] = [],
        extraEnvironment: [String: String] = [:]
    ) {
        self.workingDirectory = workingDirectory
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.shellArgs = shellArgs
        self.extraEnvironment = extraEnvironment
        let queue = DispatchQueue(label: "axiom.terminal.pty.io", qos: .userInteractive)
        self.ioQueue = queue
        self.state = Mutex(
            State(
                grid: TerminalGrid(columns: columns, rows: rows),
                parser: ANSIVTParser(),
                masterFD: -1,
                childPID: -1,
                isStarted: false,
                isExited: false,
                readSource: nil,
                onOutput: nil,
                onExit: nil
            )
        )
    }

    deinit {
        terminate()
    }

    public func start() throws {
        try start(beforeFork: {})
    }

    func start(beforeFork: () -> Void) throws {
        try state.withLock { s in
            if s.isStarted || s.isExited {
                throw PTYSessionError.alreadyStarted
            }
            s.isStarted = true
        }

        let execPath = executable ?? environment["SHELL"] ?? "/bin/zsh"
        let execArgs: [String]
        if let arguments {
            execArgs = arguments
        } else if executable == nil && shellArgs.isEmpty {
            execArgs = ["-l"]
        } else {
            execArgs = shellArgs
        }

        var mergedEnv = environment
        mergedEnv["TERM"] = "xterm-256color"
        mergedEnv["COLORTERM"] = "truecolor"
        mergedEnv["TERM_PROGRAM"] = "Axiom"
        mergedEnv["TERM_PROGRAM_VERSION"] = AxiomVersion.current
        if mergedEnv["LANG"] == nil {
            mergedEnv["LANG"] = "en_US.UTF-8"
        }

        mergedEnv.merge(extraEnvironment) { _, override in override }

        // Allocate all C strings before forkpty(3) so the child only runs async-signal-safe syscalls.
        let cExecPath = strdup(execPath)
        let cWorkDir = workingDirectory.map { strdup($0.path) }
        let argvStrings = [execPath] + execArgs
        var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgv.append(nil)

        let envStrings = mergedEnv.map { "\($0.key)=\($0.value)" }
        var cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        cEnvp.append(nil)

        defer {
            free(cExecPath)
            if let cWorkDir {
                free(cWorkDir)
            }
            for ptr in cArgv {
                free(ptr)
            }
            for ptr in cEnvp {
                free(ptr)
            }
        }

        beforeFork()
        try state.withLock { s in
            guard !s.isExited else { throw PTYSessionError.notRunning }
            var winSize = winsize(
                ws_row: UInt16(clamping: s.grid.rows),
                ws_col: UInt16(clamping: s.grid.columns),
                ws_xpixel: 0,
                ws_ypixel: 0
            )
            var fd: Int32 = -1
            let pid = forkpty(&fd, nil, nil, &winSize)

            if pid < 0 {
                let err = errno
                s.isStarted = false
                throw PTYSessionError.forkFailed(err)
            }

            // SAFETY: The child execs or exits without unwinding the inherited mutex.
            if pid == 0 {
                Self.resetChildSignals()
                if let cWorkDir {
                    _ = chdir(cWorkDir)
                }
                if let cExecPath {
                    cArgv.withUnsafeMutableBufferPointer { argvBuf in
                        cEnvp.withUnsafeMutableBufferPointer { envpBuf in
                            _ = execve(cExecPath, argvBuf.baseAddress, envpBuf.baseAddress)
                        }
                    }
                }
                _exit(127)
            }

            let masterFD = fd
            let currentFlags = fcntl(masterFD, F_GETFL)
            if currentFlags >= 0 {
                _ = fcntl(masterFD, F_SETFL, currentFlags | O_NONBLOCK)
            }
            _ = fcntl(masterFD, F_SETFD, FD_CLOEXEC)

            let source = DispatchSource.makeReadSource(fileDescriptor: masterFD, queue: ioQueue)
            source.setEventHandler { [weak self] in
                self?.handleReadable(fd: masterFD)
            }
            source.setCancelHandler {
                _ = Darwin.close(masterFD)
            }
            s.masterFD = masterFD
            s.childPID = pid
            s.readSource = source
            source.activate()
        }
    }

    public func write(_ string: String) {
        write(Data(string.utf8))
    }

    public func write(_ data: Data) {
        guard !data.isEmpty else {
            return
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            state.withLock { s in
                enqueueWrite(data, into: &s)
            }
        }
    }

    private func enqueueWrite(_ data: Data, into s: inout State) {
        guard s.masterFD >= 0, !data.isEmpty else { return }
        if s.writeOffset > 0 {
            s.pendingWrite.removeFirst(s.writeOffset)
            s.writeOffset = 0
        }
        s.pendingWrite.append(data)
        if s.writeSource == nil {
            drainWrites(&s)
        }
    }

    private func drainWrites(_ s: inout State) {
        while s.writeOffset < s.pendingWrite.count {
            let fd = s.masterFD
            let offset = s.writeOffset
            let written = s.pendingWrite.withUnsafeBytes { bytes in
                Darwin.write(fd, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
            }
            if written > 0 {
                s.writeOffset += written
                continue
            }
            if written < 0 && errno == EINTR { continue }
            if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                let readinessFD = fcntl(fd, F_DUPFD_CLOEXEC, 0)
                if readinessFD >= 0 {
                    let source = DispatchSource.makeWriteSource(fileDescriptor: readinessFD, queue: ioQueue)
                    source.setCancelHandler { _ = Darwin.close(readinessFD) }
                    source.setEventHandler { [weak self] in
                        guard let self else { return }
                        state.withLock { s in
                            guard s.masterFD == fd else { return }
                            s.writeSource?.cancel()
                            s.writeSource = nil
                            drainWrites(&s)
                        }
                    }
                    s.writeSource = source
                    source.activate()
                    return
                }
            }
            break
        }
        s.discardWrites()
    }

    public func resize(columns: Int, rows: Int) {
        let clampedCols = max(2, columns)
        let clampedRows = max(1, rows)
        state.withLock { s in
            s.grid.resize(columns: clampedCols, rows: clampedRows)
            guard s.masterFD >= 0 else {
                return
            }
            var winSize = winsize(
                ws_row: UInt16(clamping: clampedRows),
                ws_col: UInt16(clamping: clampedCols),
                ws_xpixel: 0,
                ws_ypixel: 0
            )
            // TIOCSWINSZ notifies the PTY driver and delivers SIGWINCH to the child process group.
            _ = ioctl(s.masterFD, TIOCSWINSZ, &winSize)
        }
    }

    public var viewportScrollOffset: Int {
        state.withLock { $0.grid.viewportScrollOffset }
    }

    public var isAlternateScreen: Bool {
        state.withLock { $0.grid.isAlternateScreen }
    }

    public var title: String? {
        state.withLock { $0.parser.title }
    }

    public var bracketedPasteEnabled: Bool {
        state.withLock { $0.parser.bracketedPasteEnabled }
    }

    public func scrollViewport(byDeltaLines delta: Int) {
        state.withLock { $0.grid.scrollViewport(byDeltaLines: delta) }
    }

    public func scrollToBottom() {
        state.withLock { $0.grid.scrollToBottom() }
    }

    public func clearScrollback() {
        state.withLock { $0.grid.clearScrollback() }
    }

    public func search(_ query: String, caseSensitive: Bool = false) -> [TerminalSearchMatch] {
        state.withLock { $0.grid.search(query, caseSensitive: caseSensitive) }
    }

    public func promptRows() -> [Int] {
        state.withLock { $0.grid.promptRows }
    }

    public func scrollToHistoryRow(_ historyRow: Int) {
        state.withLock { $0.grid.scrollToHistoryRow(historyRow) }
    }

    @discardableResult
    public func jumpToPreviousPrompt() -> Bool {
        state.withLock { $0.grid.jumpToPreviousPrompt() }
    }

    @discardableResult
    public func jumpToNextPrompt() -> Bool {
        state.withLock { $0.grid.jumpToNextPrompt() }
    }

    package func injectOutputForTesting(_ data: Data) {
        let callback: (@Sendable () -> Void)? = state.withLock { s in
            _ = s.parser.feed(data, into: &s.grid)
            return s.onOutput
        }
        callback?()
    }

    public func snapshot(scrollbackOffset: Int = 0) -> TerminalSnapshot {
        state.withLock { Self.makeSnapshot($0, scrollbackOffset: scrollbackOffset) }
    }

    public func viewportSnapshot() -> TerminalSnapshot {
        state.withLock { Self.makeSnapshot($0, scrollbackOffset: $0.grid.viewportScrollOffset) }
    }

    public func selectionRows(
        _ historyRows: ClosedRange<Int>,
        isAlternateScreen: Bool
    ) -> [[TerminalCell]]? {
        state.withLock { s in
            let liveRow = s.grid.liveRow
            let relativeRows = (historyRows.lowerBound - liveRow)...(historyRows.upperBound - liveRow)
            guard s.grid.isAlternateScreen == isAlternateScreen,
                  relativeRows.lowerBound >= -s.grid.scrollbackCount,
                  relativeRows.upperBound < s.grid.rows
            else { return nil }

            return relativeRows.map { row in
                // Relative rows before the live grid are addressed through the top of the viewport.
                s.grid.visibleRow(max(0, row), scrollbackOffset: max(0, -row))
            }
        }
    }

    private static func makeSnapshot(_ state: State, scrollbackOffset: Int) -> TerminalSnapshot {
        let grid = state.grid
        let offset = min(max(0, scrollbackOffset), grid.scrollbackCount)
        return TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(scrollbackOffset: offset),
            cursor: grid.cursor,
            scrollbackCount: grid.scrollbackCount,
            title: state.parser.title,
            bracketedPasteEnabled: state.parser.bracketedPasteEnabled,
            viewportScrollOffset: offset,
            isAlternateScreen: grid.isAlternateScreen,
            liveRow: grid.liveRow,
            hyperlinks: grid.allHyperlinks,
            promptRows: grid.promptRows
        )
    }

    public func terminate() {
        state.withLock { s in
            if s.childPID > 0 {
                let foreground = s.masterFD >= 0 ? tcgetpgrp(s.masterFD) : s.foregroundGroup
                Self.terminateProcess(s.childPID, foregroundGroup: foreground)
            }
            s.discardWrites()
            s.readSource?.cancel()
            s.readSource = nil
            s.outputNotificationPending = false
            s.masterFD = -1
            s.childPID = -1
            s.isExited = true
        }
    }

    private static func terminateProcess(_ pid: pid_t, foregroundGroup: pid_t) {
        let groups = foregroundGroup > 0 && foregroundGroup != pid && foregroundGroup != getpgrp()
            ? [pid, foregroundGroup] : [pid]
        for group in groups {
            _ = killpg(group, SIGHUP)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(200)) {
            for group in groups {
                _ = killpg(group, SIGKILL)
            }
            _ = Darwin.kill(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
    }

    enum ReadBatchResult: Equatable {
        case exhaustedBudget
        case drained
        case closed
    }

    static func readBatch(
        read: (UnsafeMutableRawBufferPointer) -> Int,
        consume: (UnsafeRawBufferPointer) -> Void,
        onProgress: () -> Void
    ) -> ReadBatchResult {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        var didReadAny = false
        defer {
            if didReadAny { onProgress() }
        }

        for _ in 0..<16 {
            let count = buffer.withUnsafeMutableBytes(read)
            if count > 0 {
                didReadAny = true
                buffer.withUnsafeBytes { bytes in
                    consume(UnsafeRawBufferPointer(rebasing: bytes.prefix(count)))
                }
            } else if count == 0 {
                return .closed
            } else {
                let error = errno
                if error == EINTR { continue }
                if error == EAGAIN || error == EWOULDBLOCK { return .drained }
                // A macOS PTY master returns EIO once all slave descriptors close.
                return .closed
            }
        }

        return .exhaustedBudget
    }

    private func handleReadable(fd: Int32, continuing: Bool = false) {
        let shouldRead = state.withLock { s in
            guard s.masterFD == fd, continuing || !s.readContinuationPending else { return false }
            s.readContinuationPending = false
            return true
        }
        guard shouldRead else { return }

        let result = Self.readBatch { bytes in
            Darwin.read(fd, bytes.baseAddress, bytes.count)
        } consume: { bytes in
            state.withLock { s in
                guard s.masterFD == fd else { return }
                let replies = s.parser.feed(bytes, into: &s.grid)
                enqueueWrite(replies, into: &s)
            }
        } onProgress: {
            self.scheduleCoalescedOutputNotification(for: fd)
        }

        switch result {
        case .exhaustedBudget:
            state.withLock { $0.readContinuationPending = true }
            ioQueue.async { [weak self] in
                self?.handleReadable(fd: fd, continuing: true)
            }
        case .drained:
            break
        case .closed:
            finishSession()
        }
    }

    private func scheduleCoalescedOutputNotification(for fd: Int32) {
        let now = DispatchTime.now().uptimeNanoseconds
        let action: (immediate: (@Sendable () -> Void)?, delayNanoseconds: UInt64?) = state.withLock { s in
            guard s.masterFD == fd, let callback = s.onOutput else {
                return (nil, nil)
            }
            guard !s.outputNotificationPending else {
                return (nil, nil)
            }
            let elapsed = now >= s.lastOutputNotificationUptime ? now - s.lastOutputNotificationUptime : 0
            if elapsed >= Self.outputCoalesceIntervalNanoseconds {
                s.lastOutputNotificationUptime = now
                return (callback, nil)
            }
            s.outputNotificationPending = true
            return (nil, Self.outputCoalesceIntervalNanoseconds - elapsed)
        }

        if let immediate = action.immediate {
            immediate()
        } else if let delay = action.delayNanoseconds {
            ioQueue.asyncAfter(deadline: .now() + .nanoseconds(Int(delay))) { [weak self] in
                guard let self else { return }
                let callback: (@Sendable () -> Void)? = self.state.withLock { s in
                    guard s.outputNotificationPending else { return nil }
                    s.outputNotificationPending = false
                    s.lastOutputNotificationUptime = DispatchTime.now().uptimeNanoseconds
                    return s.onOutput
                }
                callback?()
            }
        }
    }

    private func finishSession() {
        let pendingOutputCallback: (@Sendable () -> Void)? = state.withLock { s in
            guard s.masterFD >= 0 else { return nil }
            s.foregroundGroup = tcgetpgrp(s.masterFD)
            s.discardWrites()
            s.readSource?.cancel()
            s.readSource = nil
            s.masterFD = -1
            if s.outputNotificationPending {
                s.outputNotificationPending = false
                s.lastOutputNotificationUptime = DispatchTime.now().uptimeNanoseconds
                return s.onOutput
            }
            return nil
        }
        pendingOutputCallback?()
        reapExitedChild()
    }

    private func reapExitedChild() {
        let result: (retry: Bool, status: Int32, callback: (@Sendable (Int32) -> Void)?) = state.withLock { s in
            guard s.childPID > 0 else { return (false, 0, nil) }
            var status: Int32 = 0
            let result = waitpid(s.childPID, &status, WNOHANG)
            if result == 0 || (result < 0 && errno == EINTR) {
                return (true, 0, nil)
            }
            s.childPID = -1
            s.isExited = true
            return (false, Self.decodeExitStatus(status), s.onExit)
        }

        if result.retry {
            ioQueue.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
                self?.reapExitedChild()
            }
        } else {
            result.callback?(result.status)
        }
    }

    private static func decodeExitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7F
        if signal == 0 {
            return (status >> 8) & 0xFF
        }
        return 128 + signal
    }

    private static func resetChildSignals() {
        let signals: [Int32] = [
            SIGPIPE, SIGINT, SIGQUIT, SIGTSTP, SIGTTIN, SIGTTOU, SIGCHLD, SIGHUP, SIGTERM,
        ]
        for sig in signals {
            _ = Darwin.signal(sig, SIG_DFL)
        }
    }
}
