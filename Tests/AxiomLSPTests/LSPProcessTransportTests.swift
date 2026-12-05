@testable import AxiomLSP
import Dispatch
import Foundation
import Synchronization
import XCTest

final class LSPProcessTransportTests: XCTestCase {
    private final class InstrumentedWriteHandle: LSPTransportWriteHandle, @unchecked Sendable {
        struct Snapshot: Sendable {
            var isClosed = false
            var isWriteActive = false
            var closeCount = 0
            var writeCount = 0
            var wroteWhileClosed = false
            var closedBeforeWriteFinished = false
        }

        private let fileHandle: FileHandle
        private let state = Mutex(Snapshot())
        private let writeEnteredContinuation: AsyncStream<Void>.Continuation
        let writeEnteredStream: AsyncStream<Void>
        private let allowWriteFinish = DispatchSemaphore(value: 0)

        init(fileHandle: FileHandle) {
            self.fileHandle = fileHandle
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            self.writeEnteredStream = stream
            self.writeEnteredContinuation = continuation
        }

        func resumeWrite() {
            allowWriteFinish.signal()
        }

        func snapshot() -> Snapshot {
            state.withLock { $0 }
        }

        func writeAll(_ data: Data) throws {
            let shouldPause = state.withLock { box -> Bool in
                if box.isClosed {
                    box.wroteWhileClosed = true
                }
                box.isWriteActive = true
                box.writeCount += 1
                return box.writeCount == 1
            }

            if shouldPause {
                writeEnteredContinuation.yield(())
                writeEnteredContinuation.finish()
                _ = allowWriteFinish.wait(timeout: .now() + 5)
            }

            let closedMidWrite = state.withLock { box -> Bool in
                let wasClosed = box.isClosed
                if wasClosed {
                    box.closedBeforeWriteFinished = true
                }
                box.isWriteActive = false
                return wasClosed
            }
            if closedMidWrite {
                throw LSPTransportError.writeFailed
            }
        }

        func close() throws {
            state.withLock { box in
                if box.isWriteActive {
                    box.closedBeforeWriteFinished = true
                }
                box.isClosed = true
                box.closeCount += 1
            }
            try fileHandle.close()
        }
    }

    func testTerminateWaitsForInFlightWriteBeforeClosingStdinHandle() async throws {
        let capturedHandle = Mutex<InstrumentedWriteHandle?>(nil)
        let (exitStream, exitContinuation) = AsyncStream<Int32>.makeStream()

        let transport = LSPProcessTransport(
            executableURL: URL(fileURLWithPath: "/bin/cat"),
            onMessage: { _ in },
            onExit: { status in
                exitContinuation.yield(status)
                exitContinuation.finish()
            },
            makeWriteHandle: { fileHandle in
                let handle = InstrumentedWriteHandle(fileHandle: fileHandle)
                capturedHandle.withLock { $0 = handle }
                return handle
            }
        )

        try transport.start()
        let handle = try XCTUnwrap(capturedHandle.withLock { $0 })

        let firstSend = Task {
            try await transport.send(.notification(method: "first"))
        }
        var entered = false
        for await _ in handle.writeEnteredStream {
            entered = true
            break
        }
        XCTAssertTrue(entered)

        transport.terminate()

        let queuedSend = Task {
            try await transport.send(.notification(method: "queued"))
        }

        let whilePaused = handle.snapshot()
        XCTAssertFalse(whilePaused.isClosed)
        XCTAssertTrue(whilePaused.isWriteActive)
        XCTAssertEqual(whilePaused.closeCount, 0)

        handle.resumeWrite()

        try await firstSend.value

        do {
            try await queuedSend.value
            XCTFail("Expected queued send after terminate to fail")
        } catch let error as LSPTransportError {
            switch error {
            case .writeFailed, .processTerminated:
                break
            default:
                XCTFail("Unexpected transport error: \(error)")
            }
        }

        let afterClose = handle.snapshot()
        XCTAssertEqual(afterClose.writeCount, 1)
        XCTAssertFalse(afterClose.wroteWhileClosed)
        XCTAssertFalse(afterClose.closedBeforeWriteFinished)
        XCTAssertTrue(afterClose.isClosed)
        XCTAssertEqual(afterClose.closeCount, 1)

        do {
            try await transport.send(.notification(method: "after"))
            XCTFail("Expected send after close to fail")
        } catch let error as LSPTransportError {
            switch error {
            case .writeFailed, .processTerminated:
                break
            default:
                XCTFail("Unexpected transport error: \(error)")
            }
        }

        XCTAssertEqual(handle.snapshot().writeCount, 1)
        for await _ in exitStream {
            break
        }
    }
}
