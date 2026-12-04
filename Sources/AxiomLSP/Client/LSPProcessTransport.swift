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

public final class LSPProcessTransport: Sendable {
    private enum LifecycleState {
        case idle
        case running(RunningState)
        case terminated(Int32)
    }

    private struct RunningState {
        let process: Process
        let stdinPipe: Pipe
        let stdoutSource: any DispatchSourceRead
        let stderrSource: any DispatchSourceRead
        var stdinClosed: Bool
    }

    // State is accessed exclusively under lock; non-Sendable Foundation/Dispatch handles never escape.
    private struct Box: @unchecked Sendable {
        var lifecycle: LifecycleState = .idle
        var didNotifyExit: Bool = false
    }

    public let executableURL: URL
    public let arguments: [String]
    public let currentDirectoryURL: URL?
    public let environment: [String: String]?

    private let onMessage: @Sendable (Result<JSONRPCMessage, Error>) -> Void
    private let onStderr: (@Sendable (Data) -> Void)?
    private let onExit: @Sendable (Int32) -> Void

    private let readQueue = DispatchQueue(label: "com.axiom.lsp.transport.read", qos: .userInitiated)
    private let stderrQueue = DispatchQueue(label: "com.axiom.lsp.transport.stderr", qos: .utility)
    private let writeQueue = DispatchQueue(label: "com.axiom.lsp.transport.write", qos: .userInitiated)
    private let state = Mutex(Box())

    public init(
        executableURL: URL,
        arguments: [String] = [],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        onMessage: @escaping @Sendable (Result<JSONRPCMessage, Error>) -> Void,
        onStderr: (@Sendable (Data) -> Void)? = nil,
        onExit: @escaping @Sendable (Int32) -> Void
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.currentDirectoryURL = currentDirectoryURL
        self.environment = environment
        self.onMessage = onMessage
        self.onStderr = onStderr
        self.onExit = onExit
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
                        stdinPipe: stdinPipe,
                        stdoutSource: stdoutSource,
                        stderrSource: stderrSource,
                        stdinClosed: false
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
            try? stdinPipe.fileHandleForWriting.close()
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

    public func send(_ message: JSONRPCMessage) async throws {
        let frame = try JSONRPCFramer.encode(message)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LSPTransportError.notStarted)
                    return
                }
                do {
                    try self.writeFrameSynchronously(frame)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func terminate() {
        let runningToStop: RunningState? = state.withLock { box in
            guard case .running(var running) = box.lifecycle else {
                return nil
            }
            if !running.stdinClosed {
                try? running.stdinPipe.fileHandleForWriting.close()
                running.stdinClosed = true
                box.lifecycle = .running(running)
            }
            return running
        }

        guard let running = runningToStop else { return }
        if running.process.isRunning {
            running.process.terminate()
        }
    }

    private func writeFrameSynchronously(_ frame: Data) throws {
        let fd: Int32 = try state.withLock { box in
            switch box.lifecycle {
            case .idle:
                throw LSPTransportError.notStarted
            case .terminated(let status):
                throw LSPTransportError.processTerminated(status)
            case .running(let running):
                guard !running.stdinClosed else {
                    throw LSPTransportError.writeFailed
                }
                return running.stdinPipe.fileHandleForWriting.fileDescriptor
            }
        }

        try frame.withUnsafeBytes { rawBuffer in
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

    private func handleTermination(status: Int32) {
        let shouldNotify: Bool = state.withLock { box in
            if case .running(let running) = box.lifecycle {
                if !running.stdinClosed {
                    try? running.stdinPipe.fileHandleForWriting.close()
                }
            }
            box.lifecycle = .terminated(status)
            if box.didNotifyExit {
                return false
            }
            box.didNotifyExit = true
            return true
        }

        if shouldNotify {
            onExit(status)
        }
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0 else { return }
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
}
