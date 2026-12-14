#if !canImport(UIKit) && canImport(AppKit)
    @testable import DisplayLink
    import XCTest

    @MainActor
    final class FrameDeliveryTests: XCTestCase {
        private final class WorkQueue: @unchecked Sendable {
            var items: [@Sendable () -> Void] = []
        }

        private func makeDelivery(
            range: DisplayLinkFrameRateRange,
            immediate: Bool = true,
        ) -> (FrameDelivery, () -> [DisplayLinkFrame], () -> Void) {
            var delivered: [DisplayLinkFrame] = []
            let queue = WorkQueue()
            let delivery = FrameDelivery(
                frameRateRange: range,
                onFrame: { delivered.append($0) },
                schedule: { work in
                    if immediate {
                        work()
                    } else {
                        queue.items.append(work)
                    }
                },
            )
            return (
                delivery,
                { delivered },
                {
                    let batch = queue.items
                    queue.items.removeAll()
                    batch.forEach { $0() }
                },
            )
        }

        func testSlowRateUsesRefreshPeriodDespiteOutputLeadTime() {
            let period = 1.0 / 60.0
            let (delivery, frames, _) = makeDelivery(range: .init(minimum: 30, maximum: 30, preferred: 30))

            // Simulate VM CVDisplayLink where outputTimestamp - timestamp is ~23ms on a 60 Hz display.
            for tick in 0 ..< 10 {
                let output = 100.0 + Double(tick) * period
                let now = output - 0.023
                delivery.enqueue(timestamp: now, outputTimestamp: output, refreshPeriod: period)
            }

            let received = frames()
            XCTAssertEqual(received.count, 5, "30 fps on 60 Hz must deliver every 2nd refresh")
            for frame in received {
                XCTAssertEqual(frame.duration, 1.0 / 30.0, accuracy: 1e-6)
            }
        }

        func testSlowRateOn120HzDisplayAndHalfInteger40FpsOn60Hz() {
            let period120 = 1.0 / 120.0
            let (delivery30, frames30, _) = makeDelivery(range: .init(minimum: 30, maximum: 30, preferred: 30))
            for tick in 0 ..< 16 {
                let output = 10.0 + Double(tick) * period120
                delivery30.enqueue(timestamp: output - period120, outputTimestamp: output, refreshPeriod: period120)
            }
            XCTAssertEqual(frames30().count, 4)
            XCTAssertEqual(frames30().last?.duration ?? 0, 1.0 / 30.0, accuracy: 1e-6)

            // 40 fps on 60 Hz rounds cleanly to 2 refreshes (30 Hz) without 1/2 oscillation.
            let period60 = 1.0 / 60.0
            let (delivery40, frames40, _) = makeDelivery(range: .init(minimum: 40, maximum: 40, preferred: 40))
            for tick in 0 ..< 12 {
                let output = 10.0 + Double(tick) * period60
                delivery40.enqueue(timestamp: output - period60, outputTimestamp: output, refreshPeriod: period60)
            }
            XCTAssertEqual(frames40().count, 6)
            for frame in frames40() {
                XCTAssertEqual(frame.duration, 2.0 * period60, accuracy: 1e-6)
            }
        }

        func testJitterWithinHalfRefreshDoesNotSlip() {
            let period = 1.0 / 60.0
            let (delivery, frames, _) = makeDelivery(range: .init(minimum: 30, maximum: 30, preferred: 30))
            delivery.enqueue(timestamp: 1.0, outputTimestamp: 1.0 + period, refreshPeriod: period)
            // Slightly early vsync (1.6 * period >= 1.5 * period threshold) must still deliver.
            delivery.enqueue(timestamp: 1.0 + 1.6 * period, outputTimestamp: 1.0 + 2.6 * period, refreshPeriod: period)
            XCTAssertEqual(frames().count, 2)
        }

        func testBackpressureDropsWithoutAdvancingLastDelivered() {
            let period = 1.0 / 60.0
            let (delivery, frames, drain) = makeDelivery(
                range: .init(minimum: 30, maximum: 30, preferred: 30),
                immediate: false,
            )

            delivery.enqueue(timestamp: 10.0, outputTimestamp: 10.0 + period, refreshPeriod: period)
            // Main thread is still busy at tick 2 (which would normally deliver).
            delivery.enqueue(timestamp: 10.0 + 2 * period, outputTimestamp: 10.0 + 3 * period, refreshPeriod: period)
            drain()
            XCTAssertEqual(frames().count, 1)

            // Tick 3 must deliver immediately because tick 2 was coalesced away, not delivered.
            delivery.enqueue(timestamp: 10.0 + 3 * period, outputTimestamp: 10.0 + 4 * period, refreshPeriod: period)
            drain()
            XCTAssertEqual(frames().count, 2)
        }

        func testUnthrottledAndPreferredZeroRangesAndTimestampZero() {
            let period = 1.0 / 60.0
            let (allZero, allZeroFrames, _) = makeDelivery(range: .init(minimum: 0, maximum: 0, preferred: 0))
            for tick in 0 ..< 4 {
                let t = Double(tick) * period
                allZero.enqueue(timestamp: t, outputTimestamp: t + period, refreshPeriod: period)
            }
            XCTAssertEqual(allZeroFrames().count, 4, "timestamp 0 and all-zero range must deliver every refresh")

            let (noPref, noPrefFrames, _) = makeDelivery(range: .init(minimum: 15, maximum: 30, preferred: 0))
            for tick in 0 ..< 6 {
                let t = 5.0 + Double(tick) * period
                noPref.enqueue(timestamp: t, outputTimestamp: t + period, refreshPeriod: period)
            }
            XCTAssertEqual(noPrefFrames().count, 3, "preferred == 0 must fall back to maximum")
        }

        func testDegenerateRefreshAndTimestampsNeverProduceNaNOrNonPositiveDuration() {
            let (delivery, frames, _) = makeDelivery(range: .init(minimum: 30, maximum: 30, preferred: 30))
            delivery.enqueue(timestamp: 1.0, outputTimestamp: 1.0, refreshPeriod: 0)
            delivery.enqueue(timestamp: 2.0, outputTimestamp: 1.5, refreshPeriod: -0.01)
            delivery.enqueue(timestamp: 3.0, outputTimestamp: 3.0, refreshPeriod: .nan)

            let received = frames()
            XCTAssertEqual(received.count, 3)
            for frame in received {
                XCTAssertTrue(frame.duration.isFinite)
                XCTAssertGreaterThan(frame.duration, 0)
            }
        }
    }
#endif
