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

    public init(
        columns: Int,
        rows: Int,
        cells: [[TerminalCell]],
        cursor: TerminalCursorState,
        scrollbackCount: Int,
        title: String?,
        bracketedPasteEnabled: Bool,
        viewportScrollOffset: Int = 0,
        isAlternateScreen: Bool = false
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
        var onOutput: (@Sendable () -> Void)?
        var onExit: (@Sendable (Int32) -> Void)?
    }

    private let workingDirectory: URL?
    private let executable: String?
    private let arguments: [String]?
    private let shellArgs: [String]
    private let extraEnvironment: [String: String]
    private let environment: [String: String]
    private let ioQueue: DispatchQueue
    private let ioQueueKey = DispatchSpecificKey<UInt8>()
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
        queue.setSpecific(key: ioQueueKey, value: 1)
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
        let initialSize: (columns: Int, rows: Int) = try state.withLock { s in
            if s.isStarted {
                throw PTYSessionError.alreadyStarted
            }
            s.isStarted = true
            return (s.grid.columns, s.grid.rows)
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

        var winSize = winsize(
            ws_row: UInt16(clamping: initialSize.rows),
            ws_col: UInt16(clamping: initialSize.columns),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        var masterFD: Int32 = -1
        let pid = forkpty(&masterFD, nil, nil, &winSize)

        if pid < 0 {
            let err = errno
            state.withLock { $0.isStarted = false }
            throw PTYSessionError.forkFailed(err)
        }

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

        state.withLock { s in
            s.masterFD = masterFD
            s.childPID = pid
            s.readSource = source
        }

        source.resume()
    }

    public func write(_ string: String) {
        write(Data(string.utf8))
    }

    public func write(_ data: Data) {
        guard !data.isEmpty else {
            return
        }
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else {
                return
            }
            var offset = 0
            let total = rawBuffer.count
            while offset < total {
                let result: (written: Int, err: Int32) = state.withLock { s in
                    guard s.masterFD >= 0 else {
                        return (-1, EBADF)
                    }
                    let n = Darwin.write(s.masterFD, base.advanced(by: offset), total - offset)
                    return (n, n < 0 ? errno : 0)
                }
                if result.written > 0 {
                    offset += result.written
                } else if result.err == EINTR {
                    continue
                } else if result.err == EAGAIN || result.err == EWOULDBLOCK {
                    usleep(1_000)
                } else {
                    break
                }
            }
        }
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

    public func scrollViewport(byDeltaLines delta: Int) {
        state.withLock { $0.grid.scrollViewport(byDeltaLines: delta) }
    }

    public func scrollToBottom() {
        state.withLock { $0.grid.scrollToBottom() }
    }

    public func clearScrollback() {
        state.withLock { $0.grid.clearScrollback() }
    }

    public func snapshot(scrollbackOffset: Int = 0) -> TerminalSnapshot {
        state.withLock { Self.makeSnapshot($0, scrollbackOffset: scrollbackOffset) }
    }

    public func viewportSnapshot() -> TerminalSnapshot {
        state.withLock { Self.makeSnapshot($0, scrollbackOffset: $0.grid.viewportScrollOffset) }
    }

    public func selectionRows(
        _ relativeRows: ClosedRange<Int>,
        isAlternateScreen: Bool
    ) -> [[TerminalCell]]? {
        state.withLock { s in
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
            isAlternateScreen: grid.isAlternateScreen
        )
    }

    public func terminate() {
        let cleanup: (pid: pid_t, source: (any DispatchSourceRead)?, alreadyExited: Bool) = state.withLock { s in
            let pid = s.childPID
            let source = s.readSource
            let exited = s.isExited
            s.masterFD = -1
            s.readSource = nil
            s.childPID = -1
            s.isExited = true
            return (pid, source, exited)
        }

        if let source = cleanup.source {
            source.cancel()
            if DispatchQueue.getSpecific(key: ioQueueKey) == nil {
                ioQueue.sync {}
            }
        }

        if cleanup.pid > 0 && !cleanup.alreadyExited {
            _ = Darwin.kill(cleanup.pid, SIGHUP)
            var status: Int32 = 0
            var reaped = false
            for _ in 0..<40 {
                let r = waitpid(cleanup.pid, &status, WNOHANG)
                if r == cleanup.pid || r < 0 {
                    reaped = true
                    break
                }
                usleep(5_000)
            }
            if !reaped {
                _ = Darwin.kill(cleanup.pid, SIGKILL)
                _ = waitpid(cleanup.pid, &status, 0)
            }
        }
    }

    private func handleReadable(fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        var didReadAny = false
        var shouldClose = false

        while true {
            let n = buffer.withUnsafeMutableBytes { rawBuf in
                Darwin.read(fd, rawBuf.baseAddress, rawBuf.count)
            }
            if n > 0 {
                didReadAny = true
                buffer.withUnsafeBytes { rawBuf in
                    let slice = UnsafeRawBufferPointer(rebasing: rawBuf.prefix(n))
                    state.withLock { s in
                        s.parser.feed(slice, into: &s.grid)
                    }
                }
            } else if n == 0 {
                shouldClose = true
                break
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    break
                }
                // On macOS, reading a PTY master returns EIO once all slave descriptors close.
                shouldClose = true
                break
            }
        }

        if didReadAny {
            let callback = state.withLock { $0.onOutput }
            callback?()
        }

        if shouldClose {
            finishSession()
        }
    }

    private func finishSession() {
        let info: (pid: pid_t, source: (any DispatchSourceRead)?, callback: (@Sendable (Int32) -> Void)?) = state.withLock { s in
            if s.isExited {
                return (-1, nil, nil)
            }
            s.isExited = true
            let pid = s.childPID
            let source = s.readSource
            s.masterFD = -1
            s.childPID = -1
            s.readSource = nil
            return (pid, source, s.onExit)
        }

        info.source?.cancel()

        var exitCode: Int32 = 0
        if info.pid > 0 {
            var status: Int32 = 0
            while waitpid(info.pid, &status, 0) < 0 && errno == EINTR {}
            exitCode = Self.decodeExitStatus(status)
        }

        info.callback?(exitCode)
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
