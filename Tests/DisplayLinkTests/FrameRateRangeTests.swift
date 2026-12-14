@testable import DisplayLink
import QuartzCore
import XCTest
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
final class FrameRateRangeTests: DisplayLinkTestCase {
    private static let edgeCaseRanges: [DisplayLinkFrameRateRange] = [
        .default,
        .init(maximum: 60),
        .init(maximum: 30),
        .init(minimum: 80, maximum: 30, preferred: 10),
        .init(minimum: 0, maximum: 120, preferred: 120),
        .init(minimum: 0, maximum: 120, preferred: 0),
        .init(minimum: -5, maximum: 120, preferred: 120),
        .init(minimum: 30, maximum: 60, preferred: -5),
        .init(minimum: 0, maximum: 0.5, preferred: 0.5),
        .init(minimum: .nan, maximum: 120, preferred: 120),
        .init(minimum: 60, maximum: 120, preferred: .nan),
        .init(minimum: 60, maximum: .nan, preferred: 90),
        .init(minimum: .nan, maximum: .nan, preferred: .nan),
        .init(minimum: 30, maximum: .infinity, preferred: .infinity),
        .init(minimum: 30, maximum: 60, preferred: -.infinity),
        .init(minimum: 0, maximum: 0, preferred: 0),
        .init(minimum: 0, maximum: -1, preferred: 0),
        .init(minimum: 1000, maximum: 2000, preferred: 1500),
    ]

    func testDefaultIsFullProMotion() {
        XCTAssertEqual(
            DisplayLinkFrameRateRange.default,
            DisplayLinkFrameRateRange(minimum: 60, maximum: 120, preferred: 120),
        )
    }

    func testNormalizedHonorsTheRequest() {
        let cases: [(DisplayLinkFrameRateRange, DisplayLinkFrameRateRange)] = [
            (.init(maximum: 60), .init(minimum: 60, maximum: 60, preferred: 60)),
            (.init(maximum: 30), .init(minimum: 30, maximum: 30, preferred: 30)),
            (.init(minimum: 80, maximum: 30, preferred: 10), .init(minimum: 30, maximum: 30, preferred: 30)),
            (.init(minimum: 30, maximum: 60, preferred: 0), .init(minimum: 30, maximum: 60, preferred: 0)),
            (.init(minimum: 30, maximum: 60, preferred: -5), .init(minimum: 30, maximum: 60, preferred: 30)),
            (.init(minimum: 0, maximum: 0, preferred: 0), .init(minimum: 0, maximum: 0, preferred: 0)),
            (.init(minimum: 0, maximum: 120, preferred: 120), .init(minimum: 1, maximum: 120, preferred: 120)),
            (.init(minimum: 0, maximum: 0.5, preferred: 0.5), .init(minimum: 0.5, maximum: 0.5, preferred: 0.5)),
            (.init(minimum: .nan, maximum: .nan, preferred: .nan), .init(minimum: 1, maximum: 120, preferred: 0)),
            (.init(minimum: 30, maximum: .infinity, preferred: .infinity), .init(minimum: 30, maximum: 120, preferred: 0)),
            (.default, .default),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(input.normalized, expected, "\(input)")
        }
    }

    func testNormalizedSatisfiesCoreAnimationInvariants() {
        for range in Self.edgeCaseRanges {
            let normalized = range.normalized
            XCTAssertEqual(normalized.normalized, normalized, "not idempotent for \(range)")
            if normalized == .init(minimum: 0, maximum: 0, preferred: 0) {
                continue
            }
            XCTAssertGreaterThan(normalized.minimum, 0, "\(range)")
            XCTAssertLessThanOrEqual(normalized.minimum, normalized.maximum, "\(range)")
            XCTAssertTrue(normalized.maximum.isFinite, "\(range)")
            XCTAssertTrue(
                normalized.preferred == 0
                    || (normalized.minimum ... normalized.maximum).contains(normalized.preferred),
                "\(range)",
            )
        }
    }

    private final class Target: NSObject {
        @objc func tick(_: Any) {}
    }

    func testNormalizedRangesAreAcceptedByCoreAnimation() throws {
        let target = Target()
        #if canImport(UIKit)
            let link = CADisplayLink(target: target, selector: #selector(Target.tick(_:)))
        #else
            guard #available(macOS 14.0, *) else { throw XCTSkip("CADisplayLink needs macOS 14") }
            guard let screen = NSScreen.main else { throw XCTSkip("no screen") }
            let link = screen.displayLink(target: target, selector: #selector(Target.tick(_:)))
        #endif
        defer { link.invalidate() }
        for range in Self.edgeCaseRanges {
            let normalized = range.normalized
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: normalized.minimum,
                maximum: normalized.maximum,
                preferred: normalized.preferred,
            )
        }
    }

    func testLiveLinkTicksWithEveryEdgeCaseRange() {
        let (link, recorder) = makeRecordedLink()
        for range in Self.edgeCaseRanges {
            link.preferredFrameRateRange = range
            waitForFrames(on: recorder)
        }
        withExtendedLifetime(link) {}
    }

    func testSameRateOnOneDisplaySharesASystemLink() {
        let a = DisplayLink(preferredFrameRateRange: .init(maximum: 60))
        let b = DisplayLink(preferredFrameRateRange: .init(minimum: 60, maximum: 60, preferred: 60))
        XCTAssertTrue(a.subscription === b.subscription)
        XCTAssertEqual(SharedDisplayLink.links.count, 1)
        withExtendedLifetime((a, b)) {}
    }

    func testAssigningEquivalentUnnormalizedRangeIsNoOp() {
        let link = DisplayLink(preferredFrameRateRange: .init(maximum: 60))
        let shared = link.subscription
        link.preferredFrameRateRange = .init(minimum: 60, maximum: 60, preferred: 60)
        XCTAssertTrue(link.subscription === shared)
        withExtendedLifetime(link) {}
    }

    func testDifferentRatesGetTheirOwnSystemLinks() {
        let fast = DisplayLink()
        let slow = DisplayLink(preferredFrameRateRange: .init(minimum: 30, maximum: 30, preferred: 30))
        XCTAssertFalse(fast.subscription === slow.subscription)
        XCTAssertEqual(SharedDisplayLink.links.count, 2)
        XCTAssertEqual(slow.subscription?.key.frameRateRange, .init(minimum: 30, maximum: 30, preferred: 30))
        withExtendedLifetime((fast, slow)) {}
    }

    func testChangingTheRateMovesOnlyThatLink() {
        let a = DisplayLink()
        let b = DisplayLink()
        let shared = a.subscription

        b.preferredFrameRateRange = .init(minimum: 30, maximum: 30, preferred: 30)
        XCTAssertTrue(a.subscription === shared)
        XCTAssertFalse(b.subscription === shared)
        XCTAssertEqual(shared?.subscribers.count, 1)

        b.preferredFrameRateRange = .default
        XCTAssertTrue(b.subscription === shared)
        XCTAssertEqual(SharedDisplayLink.links.count, 1)
        withExtendedLifetime((a, b)) {}
    }

    func testSlowLinkReceivesItsOwnRate() {
        let (fast, fastRecorder) = makeRecordedLink()
        let (slow, slowRecorder) = makeRecordedLink(range: .init(minimum: 30, maximum: 30, preferred: 30))
        waitForFrames(12, on: slowRecorder)

        let intervals = zip(slowRecorder.frames, slowRecorder.frames.dropFirst()).map { $1.timestamp - $0.timestamp }
        let medianInterval = intervals.sorted()[intervals.count / 2]
        let durations = slowRecorder.frames.map(\.duration).sorted()
        let medianDuration = durations[durations.count / 2]
        XCTAssertEqual(medianInterval, 1.0 / 30, accuracy: 0.004)
        XCTAssertEqual(medianDuration, 1.0 / 30, accuracy: 0.004)
        XCTAssertGreaterThan(fastRecorder.count, slowRecorder.count)
        withExtendedLifetime((fast, slow)) {}
    }
}
