import Darwin
import Dispatch
import Foundation
import Synchronization

public enum LSPTransportError: Error, Sendable, Equatable {
    case notStarted
    case alreadyStarted
    case processTerminated(Int32)
    case writeFailed
}

protocol LSPTransportWriteHandle: AnyObject, Sendable {
    func writeAll(_ data: Data) throws
    func close() throws
}

private final class FileHandleWriteChannel: LSPTransportWriteHandle, @unchecked Sendable {
    // Exclusively owned by LSPProcessTransport's synchronized write/close lifecycle.
    private let fileHandle: FileHandle

    init(fileHandle: FileHandle) {
        self.fileHandle = fileHandle
    }

    func writeAll(_ data: Data) throws {
        let fd = fileHandle.fileDescriptor
        guard fd >= 0 else {
            throw LSPTransportError.writeFailed
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(
                    fd,
                    baseAddress.advanced(by: totalWritten),
                    rawBuffer.count - totalWritten
                )
                if written > 0 {
                    totalWritten += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    throw LSPTransportError.writeFailed
                }
            }
        }
    }

    func close() throws {
        try fileHandle.close()
    }
}

public final class LSPProcessTransport: Sendable {
    private enum LifecycleState {
        case idle
        case running(RunningState)
        case terminated(Int32)
    }

    private struct RunningState {
        let process: Process
        var stdinHandle: (any LSPTransportWriteHandle)?
        let stdoutSource: any DispatchSourceRead
        let stderrSource: any DispatchSourceRead
        var stdinClosing: Bool
    }

    // State is accessed exclusively under lock; non-Sendable Foundation/Dispatch handles never escape.
    private struct Box: @unchecked Sendable {
        var lifecycle: LifecycleState = .idle
        var didNotifyExit: Bool = false
        var activeWriteCount: Int = 0
        var pendingCloseHandle: (any LSPTransportWriteHandle)?
    }

    public let executableURL: URL
    public let arguments: [String]
    public let currentDirectoryURL: URL?
    public let environment: [String: String]?

    private let onMessage: @Sendable (Result<JSONRPCMessage, Error>) -> Void
    private let onStderr: (@Sendable (Data) -> Void)?
    private let onExit: @Sendable (Int32) -> Void
    private let makeWriteHandle: @Sendable (FileHandle) -> any LSPTransportWriteHandle

    private let readQueue = DispatchQueue(label: "com.axiom.lsp.transport.read", qos: .userInitiated)
    private let stderrQueue = DispatchQueue(label: "com.axiom.lsp.transport.stderr", qos: .utility)
    private let writeQueue = DispatchQueue(label: "com.axiom.lsp.transport.write", qos: .userInitiated)
    private let state = Mutex(Box())

    public convenience init(
        executableURL: URL,
        arguments: [String] = [],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        onMessage: @escaping @Sendable (Result<JSONRPCMessage, Error>) -> Void,
        onStderr: (@Sendable (Data) -> Void)? = nil,
        onExit: @escaping @Sendable (Int32) -> Void
    ) {
        self.init(
            executableURL: executableURL,
            arguments: arguments,
            currentDirectoryURL: currentDirectoryURL,
            environment: environment,
            onMessage: onMessage,
            onStderr: onStderr,
            onExit: onExit,
            makeWriteHandle: { FileHandleWriteChannel(fileHandle: $0) }
        )
    }

    init(
        executableURL: URL,
        arguments: [String] = [],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        onMessage: @escaping @Sendable (Result<JSONRPCMessage, Error>) -> Void,
        onStderr: (@Sendable (Data) -> Void)? = nil,
        onExit: @escaping @Sendable (Int32) -> Void,
        makeWriteHandle: @escaping @Sendable (FileHandle) -> any LSPTransportWriteHandle
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.currentDirectoryURL = currentDirectoryURL
        self.environment = environment
        self.onMessage = onMessage
        self.onStderr = onStderr
        self.onExit = onExit
        self.makeWriteHandle = makeWriteHandle
    }

    deinit {
        terminate()
    }

    public func start() throws {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectoryURL
        if let environment {
            process.environment = environment
        }

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinFD = stdinPipe.fileHandleForWriting.fileDescriptor
        _ = fcntl(stdinFD, F_SETNOSIGPIPE, 1)
        let stdinHandle = makeWriteHandle(stdinPipe.fileHandleForWriting)

        let stdoutFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let stderrFD = stderrPipe.fileHandleForReading.fileDescriptor
        Self.setNonBlocking(stdoutFD)
        Self.setNonBlocking(stderrFD)

        let stdoutSource = DispatchSource.makeReadSource(fileDescriptor: stdoutFD, queue: readQueue)
        let stderrSource = DispatchSource.makeReadSource(fileDescriptor: stderrFD, queue: stderrQueue)

        try state.withLock { box in
            switch box.lifecycle {
            case .idle:
                box.lifecycle = .running(
                    RunningState(
                        process: process,
                        stdinHandle: stdinHandle,
                        stdoutSource: stdoutSource,
                        stderrSource: stderrSource,
                        stdinClosing: false
                    )
                )
            case .running:
                throw LSPTransportError.alreadyStarted
            case .terminated(let status):
                throw LSPTransportError.processTerminated(status)
            }
        }

        final class StreamState: @unchecked Sendable {
            var buffer = JSONRPCStreamBuffer()
        }
        let streamState = StreamState()
        let onMessage = self.onMessage

        stdoutSource.setEventHandler {
            var chunk = [UInt8](repeating: 0, count: 16_384)
            while true {
                let bytesRead = Darwin.read(stdoutFD, &chunk, chunk.count)
                if bytesRead > 0 {
                    streamState.buffer.append(Data(chunk[0..<bytesRead]))
                    while true {
                        do {
                            guard let message = try streamState.buffer.nextMessage() else {
                                break
                            }
                            onMessage(.success(message))
                        } catch {
                            onMessage(.failure(error))
                        }
                    }
                } else if bytesRead == 0 {
                    stdoutSource.cancel()
                    return
                } else {
                    if errno == EINTR {
                        continue
                    }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        return
                    }
                    stdoutSource.cancel()
                    return
                }
            }
        }
        // Keep the pipe alive until the read source is cancelled so the descriptor cannot be reused early.
        stdoutSource.setCancelHandler {
            try? stdoutPipe.fileHandleForReading.close()
        }

        let onStderr = self.onStderr
        stderrSource.setEventHandler {
            var chunk = [UInt8](repeating: 0, count: 4_096)
            while true {
                let bytesRead = Darwin.read(stderrFD, &chunk, chunk.count)
                if bytesRead > 0 {
                    if let onStderr {
                        onStderr(Data(chunk[0..<bytesRead]))
                    }
                } else if bytesRead == 0 {
                    stderrSource.cancel()
                    return
                } else {
                    if errno == EINTR {
                        continue
                    }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        return
                    }
                    stderrSource.cancel()
                    return
                }
            }
        }
        stderrSource.setCancelHandler {
            try? stderrPipe.fileHandleForReading.close()
        }

        process.terminationHandler = { [weak self] terminatedProcess in
            self?.handleTermination(status: terminatedProcess.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            state.withLock { box in
                box.lifecycle = .idle
            }
            // Suspended dispatch sources must be resumed after cancel before deallocation.
            stdoutSource.cancel()
            stdoutSource.resume()
            stderrSource.cancel()
            stderrSource.resume()
            try? stdinHandle.close()
            try? stdinPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            throw error
        }

        // Close parent copies of child-owned pipe ends so EOF propagates when the child exits.
        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        stdoutSource.resume()
        stderrSource.resume()
    }

    private final class PendingWrite: Sendable {
        private struct State {
            var continuation: CheckedContinuation<Void, Error>?
            var isFinished = false
        }

        private let state = Mutex(State())

        func register(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
            state.withLock {
                guard !$0.isFinished else { return false }
                $0.continuation = continuation
                return true
            }
        }

        var isFinished: Bool {
            state.withLock { $0.isFinished }
        }

        func finish(_ result: Result<Void, Error>) {
            let continuation = state.withLock {
                $0.isFinished = true
                let continuation = $0.continuation
                $0.continuation = nil
                return continuation
            }
            continuation?.resume(with: result)
        }
    }

    public func send(_ message: JSONRPCMessage) async throws {
        try Task.checkCancellation()
        let frame = try JSONRPCFramer.encode(message)
        let pending = PendingWrite()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard pending.register(continuation) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                writeQueue.async { [weak self] in
                    guard !pending.isFinished else { return }
                    pending.finish(Result {
                        guard let self else { throw LSPTransportError.notStarted }
                        try self.writeFrameSynchronously(frame)
                    })
                }
            }
        } onCancel: {
            pending.finish(.failure(CancellationError()))
        }
    }

    public func terminate() {
        let stopAction: (process: Process, handleToClose: (any LSPTransportWriteHandle)?)? = state.withLock { box in
            guard case .running(let running) = box.lifecycle else {
                return nil
            }
            let handleToClose = takeCloseableStdinHandle(in: &box)
            return (running.process, handleToClose)
        }

        guard let stopAction else { return }
        try? stopAction.handleToClose?.close()
        if stopAction.process.isRunning {
            stopAction.process.terminate()
        }
    }

    private func writeFrameSynchronously(_ frame: Data) throws {
        let handle: any LSPTransportWriteHandle = try state.withLock { box in
            switch box.lifecycle {
            case .idle:
                throw LSPTransportError.notStarted
            case .terminated(let status):
                throw LSPTransportError.processTerminated(status)
            case .running(let running):
                guard !running.stdinClosing, let stdinHandle = running.stdinHandle else {
                    throw LSPTransportError.writeFailed
                }
                box.activeWriteCount += 1
                return stdinHandle
            }
        }

        defer {
            let handleToClose: (any LSPTransportWriteHandle)? = state.withLock { box in
                box.activeWriteCount -= 1
                if box.activeWriteCount == 0 {
                    let pending = box.pendingCloseHandle
                    box.pendingCloseHandle = nil
                    return pending
                }
                return nil
            }
            try? handleToClose?.close()
        }

        try handle.writeAll(frame)
    }

    private func handleTermination(status: Int32) {
        let result: (handleToClose: (any LSPTransportWriteHandle)?, shouldNotify: Bool) = state.withLock { box in
            let handleToClose = takeCloseableStdinHandle(in: &box)
            box.lifecycle = .terminated(status)
            if box.didNotifyExit {
                return (handleToClose, false)
            }
            box.didNotifyExit = true
            return (handleToClose, true)
        }

        try? result.handleToClose?.close()

        if result.shouldNotify {
            onExit(status)
        }
    }

    private func takeCloseableStdinHandle(in box: inout Box) -> (any LSPTransportWriteHandle)? {
        guard case .running(var running) = box.lifecycle else {
            return nil
        }
        guard !running.stdinClosing, let handle = running.stdinHandle else {
            return nil
        }
        running.stdinClosing = true
        running.stdinHandle = nil
        box.lifecycle = .running(running)

        if box.activeWriteCount == 0 {
            return handle
        }
        box.pendingCloseHandle = handle
        return nil
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0 else { return }
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
}
