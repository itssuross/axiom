import CoreServices
import Dispatch
import Foundation
import Synchronization

public struct FileChangeBatch: Sendable, Equatable {
    public let changedPaths: [String]
    public let requiresFullRescan: Bool

    public init(changedPaths: [String], requiresFullRescan: Bool) {
        self.changedPaths = changedPaths
        self.requiresFullRescan = requiresFullRescan
    }
}

public final class FileSystemWatcher: Sendable {
    private final class CallbackContext: Sendable {
        let rootPath: String
        let onChange: @Sendable (FileChangeBatch) -> Void

        init(rootPath: String, onChange: @escaping @Sendable (FileChangeBatch) -> Void) {
            self.rootPath = rootPath
            self.onChange = onChange
        }
    }

    private struct StreamBox: @unchecked Sendable {
        let stream: FSEventStreamRef
    }

    private let rootPath: String
    private let latency: TimeInterval
    private let onChange: @Sendable (FileChangeBatch) -> Void
    private let queue: DispatchQueue
    private let state: Mutex<StreamBox?>

    public init(
        rootURL: URL,
        latency: TimeInterval = 0.05,
        onChange: @escaping @Sendable (FileChangeBatch) -> Void
    ) {
        self.rootPath = rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        self.latency = latency
        self.onChange = onChange
        self.queue = DispatchQueue(label: "com.axiom.fs.watcher", qos: .utility)
        self.state = Mutex(nil)
    }

    deinit {
        stop()
    }

    public func start() {
        let alreadyRunning = state.withLock { $0 != nil }
        guard !alreadyRunning else { return }

        let callbackContext = CallbackContext(rootPath: rootPath, onChange: onChange)
        let retainedInfo = Unmanaged.passRetained(callbackContext).toOpaque()

        // FSEventStreamContext retains CallbackContext independently of self to avoid retain cycles and use-after-free.
        var context = FSEventStreamContext(
            version: 0,
            info: retainedInfo,
            retain: { info in
                guard let info else { return nil }
                let obj = Unmanaged<CallbackContext>.fromOpaque(info).takeUnretainedValue()
                return UnsafeRawPointer(Unmanaged.passRetained(obj).toOpaque())
            },
            release: { info in
                guard let info else { return }
                Unmanaged<CallbackContext>.fromOpaque(info).release()
            },
            copyDescription: nil
        )

        let pathsToWatch = [rootPath] as CFArray
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            Self.eventCallback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            Unmanaged<CallbackContext>.fromOpaque(retainedInfo).release()
            return
        }

        // FSEventStreamCreate invoked context.retain; balance our initial passRetained.
        Unmanaged<CallbackContext>.fromOpaque(retainedInfo).release()

        let installed = state.withLock { box -> Bool in
            if box != nil {
                return false
            }
            box = StreamBox(stream: stream)
            return true
        }

        guard installed else {
            FSEventStreamRelease(stream)
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        if !FSEventStreamStart(stream) {
            stop()
        }
    }

    public func stop() {
        let box = state.withLock { current -> StreamBox? in
            let existing = current
            current = nil
            return existing
        }

        guard let stream = box?.stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private static let eventCallback: FSEventStreamCallback = {
        _,
        clientCallBackInfo,
        numEvents,
        eventPaths,
        eventFlags,
        _ in
        guard let clientCallBackInfo, numEvents > 0 else { return }
        let context = Unmanaged<CallbackContext>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
        let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()

        var changedPaths: [String] = []
        changedPaths.reserveCapacity(numEvents)
        var requiresFullRescan = false

        let rescanMask = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagMount
                | kFSEventStreamEventFlagUnmount
        )

        for i in 0..<numEvents {
            guard let rawPath = CFArrayGetValueAtIndex(cfPaths, i) else { continue }
            let path = Unmanaged<CFString>.fromOpaque(rawPath).takeUnretainedValue() as String
            let flag = eventFlags[i]
            if (flag & rescanMask) != 0 || path == context.rootPath {
                requiresFullRescan = true
            }
            changedPaths.append(path)
        }

        if !changedPaths.isEmpty || requiresFullRescan {
            context.onChange(
                FileChangeBatch(
                    changedPaths: changedPaths,
                    requiresFullRescan: requiresFullRescan
                )
            )
        }
    }
}
