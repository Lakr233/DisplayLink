import Foundation

@MainActor
public protocol DisplayLinkDelegate: AnyObject {
    func displayLink(_ displayLink: DisplayLink, didUpdate frame: DisplayLinkFrame)
}

public struct DisplayLinkFrame: Sendable, Equatable {
    public let timestamp: TimeInterval
    public let targetTimestamp: TimeInterval

    public var duration: TimeInterval {
        targetTimestamp - timestamp
    }

    public init(timestamp: TimeInterval, targetTimestamp: TimeInterval) {
        self.timestamp = timestamp
        self.targetTimestamp = targetTimestamp
    }
}

public struct DisplayLinkFrameRateRange: Sendable, Hashable {
    public var minimum: Float
    public var maximum: Float
    public var preferred: Float

    public init(minimum: Float = 60, maximum: Float = 120, preferred: Float = 120) {
        self.minimum = minimum
        self.maximum = maximum
        self.preferred = preferred
    }

    public static let `default` = DisplayLinkFrameRateRange()

    var normalized: DisplayLinkFrameRateRange {
        guard minimum != 0 || maximum != 0 || preferred != 0 else { return self }
        let maximum = maximum.isFinite && maximum > 0 ? maximum : Self.default.maximum
        let minimum = minimum.isFinite && minimum > 0 ? min(minimum, maximum) : min(1, maximum)
        let preferred = preferred.isFinite && preferred != 0 ? min(max(preferred, minimum), maximum) : 0
        return DisplayLinkFrameRateRange(minimum: minimum, maximum: maximum, preferred: preferred)
    }
}

@MainActor
public final class DisplayLink {
    public weak var delegate: (any DisplayLinkDelegate)?

    public var context: DisplayLinkContext {
        didSet { contextDidChange() }
    }

    public var preferredFrameRateRange: DisplayLinkFrameRateRange {
        didSet {
            guard preferredFrameRateRange != oldValue else { return }
            rebind()
        }
    }

    public var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            rebind()
        }
    }

    fileprivate(set) nonisolated(unsafe) var subscription: SharedDisplayLink?
    let order: UInt64
    private nonisolated(unsafe) var anchor: WindowAnchor?
    private(set) nonisolated(unsafe) var continuations: [UInt64: AsyncStream<DisplayLinkFrame>.Continuation] = [:]

    public init(context: DisplayLinkContext = .main, preferredFrameRateRange: DisplayLinkFrameRateRange = .default) {
        _ = SharedDisplayLink.systemEventsObserved
        self.context = context
        self.preferredFrameRateRange = preferredFrameRateRange
        order = Self.allocateID()
        Self.instances[order] = WeakLink(order: order, link: self)
        contextDidChange()
    }

    deinit {
        let order = order
        let subscription = subscription
        let anchor = anchor
        let continuations = continuations
        self.subscription = nil
        self.anchor = nil
        self.continuations = [:]
        continuations.values.forEach { $0.finish() }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                subscription?.remove(order)
                anchor?.removeFromSuperview()
                Self.instances[order] = nil
            }
        } else {
            Task { @MainActor [subscription = consume subscription, anchor = consume anchor] in
                subscription?.remove(order)
                anchor?.removeFromSuperview()
                Self.instances[order] = nil
            }
        }
    }

    public var frames: AsyncStream<DisplayLinkFrame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = Self.allocateID()
            continuations[id] = continuation
            continuation.onTermination = { [weak self] reason in
                guard case .cancelled = reason else { return }
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    private func contextDidChange() {
        anchor?.removeFromSuperview()
        anchor = context.view.map { WindowAnchor(attachingTo: $0) { [weak self] in self?.rebind() } }
        rebind()
    }

    func rebind() {
        let key = isPaused ? nil : context.display.map {
            SharedDisplayLink.Key(display: $0, frameRateRange: preferredFrameRateRange.normalized)
        }
        guard key != subscription?.key else { return }
        subscription?.remove(order)
        subscription = nil
        if let key {
            SharedDisplayLink.subscribe(self, for: key)
        }
    }

    private static var instances: [UInt64: WeakLink] = [:]
    private static var nextID: UInt64 = 0

    private static func allocateID() -> UInt64 {
        nextID += 1
        return nextID
    }

    static func rebindAll() {
        instances.values.forEach { $0.link?.rebind() }
    }
}

struct WeakLink {
    let order: UInt64
    weak var link: DisplayLink?
}

@MainActor
final class SharedDisplayLink {
    struct Key: Hashable {
        let display: Display
        let frameRateRange: DisplayLinkFrameRateRange
    }

    private(set) static var links: [Key: SharedDisplayLink] = [:]
    static let systemEventsObserved: Void = observeSystemEvents()
    static var makePlatformLink: @MainActor (
        Display,
        DisplayLinkFrameRateRange,
        @escaping @MainActor (DisplayLinkFrame) -> Void,
    ) -> PlatformLink? = PlatformLink.init

    static var isSuspended = false {
        didSet { links.values.forEach { $0.updatePlatformLink() } }
    }

    static var lastRebind: TimeInterval = 0

    static func subscribe(_ link: DisplayLink, for key: Key) {
        let target = links[key] ?? {
            let created = SharedDisplayLink(key: key)
            links[key] = created
            return created
        }()
        link.subscription = target
        let index = target.subscribers.lastIndex { $0.order < link.order }.map { $0 + 1 } ?? 0
        target.subscribers.insert(WeakLink(order: link.order, link: link), at: index)
        target.updatePlatformLink()
    }

    static func displaysDidChange() {
        DisplayLink.rebindAll()
        links.values.forEach { $0.updatePlatformLink() }
    }

    let key: Key
    private(set) var subscribers: [WeakLink] = []
    private(set) var platformLink: PlatformLink?
    private var platformLinkGeneration: UInt64 = 0

    private init(key: Key) {
        self.key = key
    }

    func remove(_ order: UInt64) {
        subscribers.removeAll { $0.order == order }
        if subscribers.isEmpty {
            Self.links[key] = nil
            platformLinkGeneration &+= 1
            platformLink = nil
        }
    }

    private func updatePlatformLink() {
        if Self.isSuspended || subscribers.isEmpty {
            platformLinkGeneration &+= 1
            platformLink = nil
        } else if platformLink == nil {
            platformLinkGeneration &+= 1
            let generation = platformLinkGeneration
            platformLink = Self.makePlatformLink(key.display, key.frameRateRange) { [weak self] frame in
                guard let self, platformLink != nil, platformLinkGeneration == generation else { return }
                deliver(frame)
            }
        }
    }

    func deliver(_ frame: DisplayLinkFrame) {
        if frame.timestamp - Self.lastRebind >= 1 {
            Self.lastRebind = frame.timestamp
            DisplayLink.rebindAll()
        }
        for subscriber in subscribers {
            guard let link = subscriber.link, link.subscription === self else { continue }
            link.delegate?.displayLink(link, didUpdate: frame)
            link.continuations.values.forEach { $0.yield(frame) }
        }
    }
}
