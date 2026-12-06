import Foundation
import QuartzCore

@MainActor
public final class MetalDisplayLinkPacer {
    public static let defaultFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    public static let defaultFrameLatency = 2

    private final class DelegateProxy: NSObject, CAMetalDisplayLinkDelegate {
        weak var owner: MetalDisplayLinkPacer?

        func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
            MainActor.assumeIsolated {
                owner?.handleUpdate(update)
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

    public var preferredFrameLatency: Int {
        displayLink.preferredFrameLatency
    }

    public init(
        metalLayer: CAMetalLayer,
        frameRateRange: CAFrameRateRange = MetalDisplayLinkPacer.defaultFrameRateRange,
        frameLatency: Int = MetalDisplayLinkPacer.defaultFrameLatency,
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
