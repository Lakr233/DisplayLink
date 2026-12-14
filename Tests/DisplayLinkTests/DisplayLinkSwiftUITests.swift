@testable import DisplayLink
import SwiftUI
import XCTest

@MainActor
private final class Probe: ObservableObject {
    @Published var frame = 0
    @Published var isPaused = false
    @Published var range = DisplayLinkFrameRateRange.default
    @Published var useSecondAction = false
    var renders = 0
    var maxSubscribers = 0
    var secondActionCalls = 0
}

private struct ProbeView: View {
    @ObservedObject var probe: Probe

    var body: some View {
        probe.renders += 1
        return Text("\(probe.frame)")
            .onDisplayLink(preferredFrameRateRange: probe.range, isPaused: probe.isPaused) { _ in
                let subscribers = SharedDisplayLink.links.values.map(\.subscribers.count).reduce(0, +)
                probe.maxSubscribers = max(probe.maxSubscribers, subscribers)
                if probe.useSecondAction {
                    probe.secondActionCalls += 1
                } else {
                    probe.frame += 1
                }
            }
    }
}

@MainActor
final class DisplayLinkSwiftUITests: DisplayLinkTestCase {
    private static var hostingControllers: [AnyObject] = []

    override func tearDown() {
        MainActor.assumeIsolated { Self.hostingControllers.removeAll() }
        super.tearDown()
    }

    func testKeepsOneLinkAcrossRendersAndStopsWhenRemoved() throws {
        let window = try makeWindow()
        let probe = Probe()
        let host = try host(ProbeView(probe: probe), in: window)

        XCTAssertTrue(spinMainRunLoop { probe.frame >= 30 })
        XCTAssertGreaterThan(probe.renders, 10)
        XCTAssertEqual(probe.maxSubscribers, 1)

        host.removeFromSuperview()
        XCTAssertTrue(spinMainRunLoop { SharedDisplayLink.links.isEmpty })
        let stopped = probe.frame
        spinMainRunLoop(for: 0.2)
        XCTAssertEqual(probe.frame, stopped)
    }

    func testIsPausedAndRangeReachTheLink() throws {
        let window = try makeWindow()
        let probe = Probe()
        _ = try host(ProbeView(probe: probe), in: window)
        XCTAssertTrue(spinMainRunLoop { probe.frame >= 3 })

        probe.isPaused = true
        XCTAssertTrue(spinMainRunLoop { SharedDisplayLink.links.isEmpty })
        let paused = probe.frame
        spinMainRunLoop(for: 0.2)
        XCTAssertEqual(probe.frame, paused)

        let range = DisplayLinkFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        probe.range = range
        probe.isPaused = false
        XCTAssertTrue(spinMainRunLoop { probe.frame > paused })
        XCTAssertEqual(SharedDisplayLink.links.values.first?.key.frameRateRange, range)
    }

    func testUpdatedActionClosureAndInitialPausedState() throws {
        let window = try makeWindow()
        let probe = Probe()
        probe.isPaused = true
        _ = try host(ProbeView(probe: probe), in: window)
        spinMainRunLoop(for: 0.1)
        XCTAssertTrue(SharedDisplayLink.links.isEmpty)
        XCTAssertEqual(probe.frame, 0)

        probe.useSecondAction = true
        probe.isPaused = false
        XCTAssertTrue(spinMainRunLoop { probe.secondActionCalls >= 3 })
        XCTAssertEqual(probe.frame, 0)

        // Default-argument overload compiles and ticks.
        var defaultCalls = 0
        _ = try host(Text("default").onDisplayLink { _ in defaultCalls += 1 }, in: window)
        XCTAssertTrue(spinMainRunLoop { defaultCalls >= 2 })
    }

    private func host(_ view: some View, in window: TestWindow) throws -> PlatformView {
        #if canImport(UIKit)
            let controller = UIHostingController(rootView: view)
            Self.hostingControllers.append(controller)
            let host = try XCTUnwrap(controller.view)
        #else
            let host = NSHostingView(rootView: view)
        #endif
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        window.contentView.addSubview(host)
        return host
    }
}
