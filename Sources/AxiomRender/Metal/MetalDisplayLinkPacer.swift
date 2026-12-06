import Foundation
import QuartzCore

@MainActor
public final class MetalDisplayLinkPacer {
    public static let defaultFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    public static let defaultFrameLatency: Float = 2.0

    private final class DelegateProxy: NSObject, CAMetalDisplayLinkDelegate {
        @MainActor weak var owner: MetalDisplayLinkPacer?

        nonisolated func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
            // SAFETY: CAMetalDisplayLink is added exclusively to RunLoop.main, so this callback executes on MainActor.
            nonisolated(unsafe) let unsafeSelf = self
            nonisolated(unsafe) let unsafeUpdate = update
            MainActor.assumeIsolated {
                unsafeSelf.owner?.handleUpdate(unsafeUpdate)
            }
        }
    }

    private let displayLink: CAMetalDisplayLink
    private let delegateProxy: DelegateProxy
    private let onUpdate: (CAMetalDisplayLink.Update) -> Bool
    private var hasPendingRequest: Bool = false

    public private(set) var tickCount: Int = 0
    public private(set) var isInvalidated: Bool = false

    public var isPaused: Bool {
        displayLink.isPaused
    }

    public var preferredFrameRateRange: CAFrameRateRange {
        displayLink.preferredFrameRateRange
    }

    public var preferredFrameLatency: Float {
        displayLink.preferredFrameLatency
    }

    public init(
        metalLayer: CAMetalLayer,
        frameRateRange: CAFrameRateRange = MetalDisplayLinkPacer.defaultFrameRateRange,
        frameLatency: Float = MetalDisplayLinkPacer.defaultFrameLatency,
        onUpdate: @escaping (CAMetalDisplayLink.Update) -> Bool
    ) {
        let proxy = DelegateProxy()
        let link = CAMetalDisplayLink(metalLayer: metalLayer)
        link.preferredFrameRateRange = frameRateRange
        link.preferredFrameLatency = frameLatency
        link.isPaused = true

        self.displayLink = link
        self.delegateProxy = proxy
        self.onUpdate = onUpdate

        proxy.owner = self
        link.delegate = proxy
        link.add(to: .main, forMode: .common)
    }

    isolated deinit {
        invalidate()
    }

    public func requestFrame() {
        guard !isInvalidated else { return }
        hasPendingRequest = true
        if displayLink.isPaused {
            displayLink.isPaused = false
        }
    }

    public func pause() {
        guard !isInvalidated else { return }
        hasPendingRequest = false
        displayLink.isPaused = true
    }

    public func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        hasPendingRequest = false
        displayLink.isPaused = true
        displayLink.delegate = nil
        displayLink.invalidate()
    }

    private func handleUpdate(_ update: CAMetalDisplayLink.Update) {
        guard !isInvalidated else { return }
        tickCount += 1
        hasPendingRequest = false
        let rendered = onUpdate(update)
        if !rendered {
            hasPendingRequest = true
        }
        if !hasPendingRequest {
            displayLink.isPaused = true
        }
    }
}
