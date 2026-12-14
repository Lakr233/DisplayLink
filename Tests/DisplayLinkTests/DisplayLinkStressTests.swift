@testable import DisplayLink
import XCTest

@MainActor
final class DisplayLinkStressTests: DisplayLinkTestCase {
    func testThousandLinksEachGetEveryFrame() {
        let pairs = (0 ..< 1000).map { _ in makeRecordedLink() }
        let links = pairs.map(\.0)
        let recorders = pairs.map(\.1)
        XCTAssertEqual(SharedDisplayLink.links.count, 1)
        XCTAssertEqual(links[0].subscription?.subscribers.count, 1000)

        waitForFrames(30, on: recorders[0])
        let reference = Set(recorders[0].frames.map(\.timestamp))
        for recorder in recorders.dropFirst() {
            XCTAssertTrue(reference.isSuperset(of: recorder.frames.dropFirst().map(\.timestamp)))
            XCTAssertGreaterThanOrEqual(recorder.count, recorders[0].count - 1)
        }
        withExtendedLifetime(links) {}
    }

    func testThousandLinksOverFourRates() {
        let rates: [Float] = [120, 60, 30, 20]
        let pairs = (0 ..< 1000).map { index in
            let rate = rates[index % rates.count]
            return makeRecordedLink(range: .init(minimum: rate, maximum: rate, preferred: rate))
        }
        let links = pairs.map(\.0)
        let recorders = pairs.map(\.1)
        XCTAssertEqual(SharedDisplayLink.links.count, rates.count)
        XCTAssertEqual(Set(SharedDisplayLink.links.values.map(\.subscribers.count)), [250])
        XCTAssertTrue(spinMainRunLoop { recorders.allSatisfy { $0.count >= 3 } })
        withExtendedLifetime(links) {}
    }

    func testChurnLeavesNothingBehind() {
        let window = try? makeWindow()
        let view = PlatformView()
        window?.contentView.addSubview(view)
        let (survivor, recorder) = makeRecordedLink()

        for index in 0 ..< 10000 {
            let link = DisplayLink(context: index.isMultiple(of: 2) ? .main : .view(view))
            link.delegate = recorder
            link.preferredFrameRateRange = .init(minimum: Float(index % 60), maximum: 120, preferred: Float(index % 121))
        }
        XCTAssertEqual(SharedDisplayLink.links.values.map(\.subscribers.count).reduce(0, +), 1)
        XCTAssertTrue(view.subviews.isEmpty)
        waitForFrames(3, on: recorder)
        withExtendedLifetime(survivor) {}
    }

    func testRebindAndPauseStormEndsInTheRightState() throws {
        let window = try makeWindow()
        let view = PlatformView()
        window.contentView.addSubview(view)
        let (link, recorder) = makeRecordedLink()

        for index in 0 ..< 10000 {
            link.context = index.isMultiple(of: 3) ? .main : .view(view)
            link.isPaused = index.isMultiple(of: 7)
        }
        link.isPaused = false
        link.context = .view(view)
        XCTAssertEqual(view.subviews.count, 1)
        XCTAssertEqual(SharedDisplayLink.links.count, 1)
        XCTAssertEqual(link.subscription?.subscribers.count, 1)
        waitForFrames(3, on: recorder)
        withExtendedLifetime(link) {}
    }

    func testManyViewsMoveBetweenWindowsTogether() throws {
        let first = try makeWindow()
        let second = try makeWindow()
        let views = (0 ..< 200).map { _ in PlatformView() }
        let pairs = views.map { view in
            first.contentView.addSubview(view)
            return makeRecordedLink(context: .view(view))
        }
        let links = pairs.map(\.0)
        let recorders = pairs.map(\.1)
        waitForFrames(3, on: recorders[0])

        views.forEach { second.contentView.addSubview($0) }
        let counts = recorders.map(\.count)
        XCTAssertTrue(spinMainRunLoop { zip(recorders, counts).allSatisfy { $0.count >= $1 + 3 } })
        XCTAssertEqual(links[0].subscription?.subscribers.count, 200)

        views.forEach { $0.removeFromSuperview() }
        XCTAssertTrue(SharedDisplayLink.links.isEmpty)
        withExtendedLifetime(links) {}
    }

    func testHundredStreamConsumers() async throws {
        var link: DisplayLink? = DisplayLink()
        let consumers: [Task<Int, Never>] = try {
            let active = try XCTUnwrap(link)
            return (0 ..< 100).map { _ in countFrames(in: active.frames) }
        }()
        try? await Task.sleep(nanoseconds: 300_000_000)
        link = nil
        for consumer in consumers {
            let count = await consumer.value
            XCTAssertGreaterThan(count, 5)
        }
    }
}
