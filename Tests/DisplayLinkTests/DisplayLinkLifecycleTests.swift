@testable import DisplayLink
import QuartzCore
import XCTest
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
final class DisplayLinkLifecycleTests: DisplayLinkTestCase {
    func testDeliversRealFramesOnTheMainThread() {
        let (link, recorder) = makeRecordedLink()
        var maxClockDrift: TimeInterval = 0
        recorder.onFrame = { _, frame in
            maxClockDrift = max(maxClockDrift, abs(frame.timestamp - CACurrentMediaTime()))
        }
        waitForFrames(6, on: recorder)

        XCTAssertFalse(recorder.calledOffMainThread)
        XCTAssertLessThan(maxClockDrift, 0.5, "timestamps must use CACurrentMediaTime() host clock")
        for frame in recorder.frames {
            XCTAssertGreaterThan(frame.targetTimestamp, frame.timestamp)
            XCTAssertGreaterThan(frame.duration, 0)
            XCTAssertLessThan(frame.duration, 1)
        }
        for (previous, next) in zip(recorder.frames, recorder.frames.dropFirst()) {
            XCTAssertGreaterThan(next.timestamp, previous.timestamp)
        }
        withExtendedLifetime(link) {}
    }

    func testSystemLinkExistsOnlyWhileALinkIsAlive() {
        var link: DisplayLink? = DisplayLink()
        XCTAssertNotNil(link?.subscription?.platformLink)

        link = nil
        XCTAssertTrue(SharedDisplayLink.links.isEmpty)
        withExtendedLifetime(link) {}
    }

    func testLinksOnOneDisplayShareOneSystemLink() {
        let (a, first) = makeRecordedLink()
        let second = FrameRecorder()
        var b: DisplayLink? = DisplayLink()
        b?.delegate = second
        XCTAssertTrue(a.subscription === b?.subscription)
        XCTAssertEqual(a.subscription?.subscribers.count, 2)

        waitForFrames(3, on: first)
        waitForFrames(3, on: second)
        let shared = Set(first.frames.map(\.timestamp)).intersection(second.frames.map(\.timestamp))
        XCTAssertFalse(shared.isEmpty)

        b = nil
        assertNoFrames(on: second)
        waitForFrames(3, on: first)
        withExtendedLifetime((a, b)) {}
    }

    func testCallsFollowCreationOrderAcrossPauseAndRealRebind() {
        let offWindowView = PlatformView()

        var calls: [Int] = []
        let pairs = (0 ..< 5).map { _ in makeRecordedLink() }
        let links = pairs.map(\.0)
        let recorders = pairs.map(\.1)
        for (index, recorder) in recorders.enumerated() {
            recorder.onFrame = { _, _ in calls.append(index) }
        }

        // Pause, move across rates and contexts (actually detaching and rejoining), out of order.
        links[0].isPaused = true
        links[2].preferredFrameRateRange = .init(minimum: 30, maximum: 30, preferred: 30)
        links[3].context = .view(offWindowView)
        XCTAssertNil(links[3].subscription)
        links[3].context = .main
        links[2].preferredFrameRateRange = .default
        links[0].isPaused = false

        calls.removeAll()
        waitForFrames(3, on: recorders[4])
        XCTAssertEqual(Array(calls.prefix(5)), [0, 1, 2, 3, 4])
        withExtendedLifetime((links, recorders)) {}
    }

    func testPausingStopsFramesAndReleasesTheSubscription() {
        let (link, recorder) = makeRecordedLink()
        waitForFrames(on: recorder)

        link.isPaused = true
        XCTAssertNil(link.subscription)
        assertNoFrames(on: recorder)

        link.isPaused = false
        waitForFrames(on: recorder)
        withExtendedLifetime(link) {}
    }

    func testDelegateIsHeldWeakly() {
        let link = DisplayLink()
        weak var released: FrameRecorder?
        do {
            let recorder = FrameRecorder()
            released = recorder
            link.delegate = recorder
            waitForFrames(on: recorder)
        }
        XCTAssertNil(released)
        spinMainRunLoop(for: 0.05)
        withExtendedLifetime(link) {}
    }

    func testReleasingAndCreatingLinksInsideTheCallback() {
        var current: DisplayLink? = DisplayLink()
        var generations = 0
        let recorder = FrameRecorder()
        recorder.onFrame = { _, _ in
            guard generations < 20 else { return }
            generations += 1
            let next = DisplayLink()
            next.delegate = recorder
            current = next
        }
        current?.delegate = recorder

        XCTAssertTrue(spinMainRunLoop { generations == 20 })
        waitForFrames(3, on: recorder)
        XCTAssertEqual(current?.subscription?.subscribers.count, 1)
        current = nil
    }

    func testEarlierSubscriberPausingOrRebindingLaterSubscriberSkipsCurrentFrame() throws {
        SharedDisplayLink.makePlatformLink = { _, _, _ in nil }
        let (a, recA) = makeRecordedLink()
        let (b, recB) = makeRecordedLink()
        let (c, recC) = makeRecordedLink()
        let shared = try XCTUnwrap(a.subscription)

        recA.onFrame = { _, _ in
            b.isPaused = true
            c.preferredFrameRateRange = .init(minimum: 30, maximum: 30, preferred: 30)
        }

        shared.deliver(DisplayLinkFrame(timestamp: 10, targetTimestamp: 10.016))
        XCTAssertEqual(recA.count, 1)
        XCTAssertEqual(recB.count, 0, "paused later subscriber must not receive current tick")
        XCTAssertEqual(recC.count, 0, "rebound later subscriber must not receive current tick from old link")
        withExtendedLifetime((a, b, c)) {}
    }

    func testReleasingLinkOffMainThreadDoesNotCrashAndCleansUp() async throws {
        let window = try makeWindow()
        let view = PlatformView()
        window.contentView.addSubview(view)

        let (consumer, releaseTask): (Task<Int, Never>, Task<Void, Never>) = {
            let link = DisplayLink(context: .view(view))
            XCTAssertEqual(view.subviews.count, 1)
            let consumer = countFrames(in: link.frames)
            let releaseTask = Task.detached {
                try? await Task.sleep(nanoseconds: 50_000_000)
                _ = link
            }
            return (consumer, releaseTask)
        }()

        await releaseTask.value
        _ = await consumer.value
        XCTAssertTrue(spinMainRunLoop { view.subviews.isEmpty && SharedDisplayLink.links.isEmpty })
    }

    func testPeriodicRebindThrottledToOneSecond() throws {
        let window = try makeWindow()
        SharedDisplayLink.makePlatformLink = { _, _, _ in nil }
        SharedDisplayLink.lastRebind = 10.0

        let driver = DisplayLink()
        let shared = try XCTUnwrap(driver.subscription)

        let view = PlatformView()
        let unanchored = DisplayLink(context: .view(view))
        view.subviews.forEach { $0.removeFromSuperview() }
        window.contentView.addSubview(view)
        XCTAssertNil(unanchored.subscription)

        for t in [10.0, 10.25, 10.5, 10.99] {
            shared.deliver(DisplayLinkFrame(timestamp: t, targetTimestamp: t + 0.016))
            XCTAssertNil(unanchored.subscription, "rebindAll must not run before 1s elapses")
        }

        shared.deliver(DisplayLinkFrame(timestamp: 11.0, targetTimestamp: 11.016))
        XCTAssertTrue(unanchored.subscription === shared, "rebindAll must run once >= 1s elapses")
        withExtendedLifetime((driver, unanchored)) {}
    }

    func testDisplaysDidChangeRetriesNilPlatformLinkAndRebindsFirst() throws {
        @MainActor final class State {
            var attempts = 0
            var allowStart = false
        }
        let state = State()
        SharedDisplayLink.makePlatformLink = { display, range, onFrame in
            state.attempts += 1
            return state.allowStart ? PlatformLink(display: display, frameRateRange: range, onFrame: onFrame) : nil
        }

        let window = try makeWindow()
        let view = PlatformView()
        window.contentView.addSubview(view)

        let a = DisplayLink()
        var b: DisplayLink? = DisplayLink()
        XCTAssertNil(a.subscription?.platformLink)
        XCTAssertEqual(state.attempts, 2)

        // Removing a non-last subscriber must not spuriously retry the sleeping display.
        b = nil
        XCTAssertEqual(state.attempts, 2)

        // Strip anchor and detach view so the 30 fps link is still subscribed until displaysDidChange() calls rebindAll().
        let detached = DisplayLink(context: .view(view), preferredFrameRateRange: .init(minimum: 30, maximum: 30, preferred: 30))
        XCTAssertEqual(state.attempts, 3)
        view.subviews.forEach { $0.removeFromSuperview() }
        view.removeFromSuperview()
        XCTAssertNotNil(detached.subscription, "still subscribed until displaysDidChange() rebinds")

        state.allowStart = true
        SharedDisplayLink.displaysDidChange()
        XCTAssertNotNil(a.subscription?.platformLink)
        XCTAssertNil(detached.subscription)
        XCTAssertEqual(state.attempts, 4, "rebindAll must unbind detached link before updatePlatformLink retries")
        withExtendedLifetime((a, b, detached)) {}
    }

    func testStalePlatformLinkFramesAreDroppedAfterReplacement() {
        @MainActor final class Captures {
            var callbacks: [@MainActor (DisplayLinkFrame) -> Void] = []
        }
        let captures = Captures()
        SharedDisplayLink.makePlatformLink = { display, range, onFrame in
            captures.callbacks.append(onFrame)
            return PlatformLink(display: display, frameRateRange: range) { _ in }
        }

        let (link, recorder) = makeRecordedLink()
        XCTAssertEqual(captures.callbacks.count, 1)
        let staleCallback = captures.callbacks[0]

        SharedDisplayLink.isSuspended = true
        SharedDisplayLink.isSuspended = false
        XCTAssertEqual(captures.callbacks.count, 2)
        let currentCallback = captures.callbacks[1]

        staleCallback(DisplayLinkFrame(timestamp: 1.0, targetTimestamp: 1.016))
        XCTAssertEqual(recorder.count, 0, "stale callback from replaced PlatformLink must be ignored")

        currentCallback(DisplayLinkFrame(timestamp: 2.0, targetTimestamp: 2.016))
        XCTAssertEqual(recorder.count, 1)
        XCTAssertEqual(recorder.frames.last?.timestamp, 2.0)
        withExtendedLifetime(link) {}
    }

    func testFramesStreamDeliversAndStopsWithItsConsumer() async {
        let link = DisplayLink()
        var received: [DisplayLinkFrame] = []
        for await frame in link.frames {
            received.append(frame)
            if received.count == 5 {
                break
            }
        }
        XCTAssertEqual(received.count, 5)
        XCTAssertTrue(zip(received, received.dropFirst()).allSatisfy { $0.timestamp < $1.timestamp })
        withExtendedLifetime(link) {}
    }

    func testFramesStreamFinishesWhenTheLinkIsReleased() async throws {
        var link: DisplayLink? = DisplayLink()
        let consumer = try countFrames(in: XCTUnwrap(link?.frames))
        try? await Task.sleep(nanoseconds: 100_000_000)
        link = nil
        let count = await consumer.value
        XCTAssertGreaterThan(count, 0)
    }

    func testFramesStreamSkipsInsteadOfQueuing() async throws {
        let link = DisplayLink()
        var iterator = link.frames.makeAsyncIterator()
        _ = await iterator.next()
        try await Task.sleep(nanoseconds: 200_000_000)
        let next = await iterator.next()
        let frame = try XCTUnwrap(next)
        XCTAssertLessThan(CACurrentMediaTime() - frame.timestamp, 0.05)
        withExtendedLifetime(link) {}
    }

    func testMultipleFramesStreamsAreIndependentAndCleanUp() async throws {
        let (link, recorder) = makeRecordedLink()
        let streamB = link.frames

        // Breaking out of stream A must clean up its continuation and leave stream B running.
        let taskA = Task { @MainActor in
            for await _ in link.frames {
                XCTAssertEqual(link.continuations.count, 2)
                break
            }
        }
        await taskA.value
        XCTAssertTrue(spinMainRunLoop { link.continuations.count == 1 })

        var iterB = streamB.makeAsyncIterator()
        let rawFirstB = await iterB.next()
        let firstB = try XCTUnwrap(rawFirstB)
        XCTAssertTrue(recorder.frames.contains { $0.timestamp == firstB.timestamp })

        // Pausing stops delivery without finishing stream B; resuming continues with fresh post-resume frames.
        link.isPaused = true
        assertNoFrames(on: recorder)
        let resumeTime = CACurrentMediaTime()
        link.isPaused = false
        var freshFrame: DisplayLinkFrame?
        for _ in 0 ..< 5 {
            if let candidate = await iterB.next(), candidate.timestamp >= resumeTime {
                freshFrame = candidate
                break
            }
        }
        let resumedB = try XCTUnwrap(freshFrame)
        XCTAssertGreaterThan(resumedB.timestamp, firstB.timestamp)
        withExtendedLifetime(link) {}
    }

    func testPlatformLinkDeallocatesWithoutRetainCycle() {
        weak var weakLink: PlatformLink?
        do {
            let link = PlatformLink(display: .primary, frameRateRange: .default) { _ in }
            weakLink = link
            XCTAssertNotNil(link)
        }
        XCTAssertNil(weakLink)
    }

    func testSuspendedAndPausedLinksHoldNoRunningPlatformLink() {
        SharedDisplayLink.isSuspended = true
        let link = DisplayLink()
        XCTAssertNil(link.subscription?.platformLink)

        SharedDisplayLink.isSuspended = false
        XCTAssertNotNil(link.subscription?.platformLink)

        link.isPaused = true
        XCTAssertTrue(SharedDisplayLink.links.isEmpty)
        link.preferredFrameRateRange = .init(minimum: 30, maximum: 30, preferred: 30)
        link.context = .main
        XCTAssertTrue(SharedDisplayLink.links.isEmpty)
        withExtendedLifetime(link) {}
    }

    #if canImport(UIKit)
        func testBackgroundReleasesSystemLinksAndForegroundRestoresThem() {
            let (link, recorder) = makeRecordedLink()
            waitForFrames(on: recorder)

            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            XCTAssertNil(link.subscription?.platformLink)
            assertNoFrames(on: recorder)

            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            XCTAssertNotNil(link.subscription?.platformLink)
            waitForFrames(3, on: recorder)

            #if !os(visionOS)
                NotificationCenter.default.post(name: UIScreen.didConnectNotification, object: nil)
                NotificationCenter.default.post(name: UIScreen.didDisconnectNotification, object: nil)
                waitForFrames(2, on: recorder)
            #endif
            withExtendedLifetime(link) {}
        }
    #else
        func testDisplayChangesKeepLinksOnTheirDisplay() {
            let (link, recorder) = makeRecordedLink()
            waitForFrames(on: recorder)
            let shared = link.subscription

            NotificationCenter.default.post(name: NSWindow.didChangeScreenNotification, object: nil)
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
            XCTAssertTrue(link.subscription === shared)
            XCTAssertNotNil(link.subscription?.platformLink)
            waitForFrames(3, on: recorder)
            withExtendedLifetime(link) {}
        }
    #endif
}
