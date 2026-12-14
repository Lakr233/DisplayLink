@testable import DisplayLink
import XCTest
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
final class DisplayLinkContextTests: DisplayLinkTestCase {
    func testViewOutsideAWindowWaitsAndStartsWhenAdded() throws {
        let window = try makeWindow()
        let view = PlatformView()
        let (link, recorder) = makeRecordedLink(context: .view(view))

        XCTAssertNil(link.subscription)
        assertNoFrames(on: recorder)

        window.contentView.addSubview(view)
        XCTAssertNotNil(link.subscription)
        waitForFrames(3, on: recorder)

        view.removeFromSuperview()
        XCTAssertNil(link.subscription)
        XCTAssertTrue(SharedDisplayLink.links.isEmpty)
        assertNoFrames(on: recorder)
        withExtendedLifetime(link) {}
    }

    func testAnchorCoversViewResizesAndStaysInvisible() throws {
        let view = PlatformView(frame: CGRect(x: 20, y: 30, width: 120, height: 80))
        let link = DisplayLink(context: .view(view))
        let anchor = try XCTUnwrap(view.subviews.first as? WindowAnchor)

        XCTAssertEqual(anchor.frame, view.bounds)
        XCTAssertTrue(anchor.isHidden)
        #if canImport(UIKit)
            XCTAssertFalse(anchor.isUserInteractionEnabled)
            XCTAssertFalse(anchor.isAccessibilityElement)
        #else
            XCTAssertFalse(anchor.isAccessibilityElement())
            XCTAssertNil(anchor.hitTest(NSPoint(x: 10, y: 10)))
        #endif

        view.frame.size = CGSize(width: 300, height: 200)
        #if canImport(UIKit)
            view.layoutIfNeeded()
        #endif
        XCTAssertEqual(anchor.frame, view.bounds)
        withExtendedLifetime(link) {}
    }

    func testViewMovedBetweenWindowsKeepsTicking() throws {
        let first = try makeWindow()
        let second = try makeWindow()
        let view = PlatformView()
        first.contentView.addSubview(view)
        let (link, recorder) = makeRecordedLink(context: .view(view))
        waitForFrames(on: recorder)

        second.contentView.addSubview(view)
        waitForFrames(3, on: recorder)
        XCTAssertEqual(link.subscription?.subscribers.count, 1)
        withExtendedLifetime(link) {}
    }

    func testBindingAWindowItself() throws {
        let window = try makeWindow()
        #if canImport(UIKit)
            let (link, recorder) = makeRecordedLink(context: .view(window.window))
        #else
            let (link, recorder) = makeRecordedLink(context: .view(window.contentView))
        #endif
        waitForFrames(3, on: recorder)
        withExtendedLifetime(link) {}
    }

    func testRebindingMovesTheSubscriptionAndTheAnchor() throws {
        let window = try makeWindow()
        let viewA = PlatformView()
        let viewB = PlatformView()
        window.contentView.addSubview(viewA)
        window.contentView.addSubview(viewB)

        let (link, recorder) = makeRecordedLink(context: .view(viewA))
        waitForFrames(on: recorder)
        XCTAssertEqual(viewA.subviews.count, 1)
        XCTAssertTrue(viewB.subviews.isEmpty)

        link.context = .view(viewB)
        XCTAssertTrue(viewA.subviews.isEmpty)
        XCTAssertEqual(viewB.subviews.count, 1)
        waitForFrames(3, on: recorder)

        link.context = .main
        XCTAssertTrue(viewB.subviews.isEmpty)
        waitForFrames(3, on: recorder)

        viewB.removeFromSuperview()
        waitForFrames(3, on: recorder)

        link.context = .view(viewA)
        XCTAssertEqual(viewA.subviews.count, 1)
        waitForFrames(3, on: recorder)
        withExtendedLifetime(link) {}
    }

    func testRemovingAllSubviewsStopsTrackingUntilContextReset() throws {
        let window = try makeWindow()
        let view = PlatformView()
        let (link, recorder) = makeRecordedLink(context: .view(view))
        XCTAssertEqual(view.subviews.count, 1)

        view.subviews.forEach { $0.removeFromSuperview() }
        XCTAssertTrue(view.subviews.isEmpty)

        window.contentView.addSubview(view)
        XCTAssertNil(link.subscription)
        assertNoFrames(on: recorder)

        link.context = .view(view)
        XCTAssertEqual(view.subviews.count, 1)
        XCTAssertNotNil(link.subscription)
        waitForFrames(3, on: recorder)

        // Ancestor container detach/reattach and cell reuse cycle.
        let container = PlatformView()
        view.removeFromSuperview()
        container.addSubview(view)
        XCTAssertNil(link.subscription)
        window.contentView.addSubview(container)
        waitForFrames(3, on: recorder)
        container.removeFromSuperview()
        XCTAssertNil(link.subscription)
        assertNoFrames(on: recorder)
        window.contentView.addSubview(container)
        waitForFrames(3, on: recorder)
        withExtendedLifetime(link) {}
    }

    func testReleasedViewStopsItsLinkAndHoldsViewWeakly() throws {
        let window = try makeWindow()
        weak var releasedView: PlatformView?
        let link: DisplayLink
        let recorder = FrameRecorder()
        link = autoreleasepool {
            let view = PlatformView()
            releasedView = view
            window.contentView.addSubview(view)
            let created = DisplayLink(context: .view(view))
            created.delegate = recorder
            waitForFrames(on: recorder)
            view.removeFromSuperview()
            return created
        }
        XCTAssertTrue(spinMainRunLoop { releasedView == nil }, "DisplayLinkContext must hold the view weakly")
        XCTAssertNil(link.subscription)
        assertNoFrames(on: recorder)

        // Self-owning view acting as its own delegate must not retain-cycle.
        final class SelfOwnedCanvas: PlatformView, DisplayLinkDelegate {
            lazy var link = DisplayLink(context: .view(self))
            func displayLink(_: DisplayLink, didUpdate _: DisplayLinkFrame) {}
        }
        weak var releasedCanvas: SelfOwnedCanvas?
        autoreleasepool {
            let canvas = SelfOwnedCanvas()
            releasedCanvas = canvas
            canvas.link.delegate = canvas
            window.contentView.addSubview(canvas)
            XCTAssertNotNil(canvas.link.subscription)
            canvas.removeFromSuperview()
        }
        XCTAssertTrue(spinMainRunLoop { releasedCanvas == nil }, "self-owning delegate view must not retain-cycle")
        withExtendedLifetime(link) {}
    }

    func testReleasingTheLinkRemovesItsAnchor() {
        let view = PlatformView()
        var link: DisplayLink? = DisplayLink(context: .view(view))
        XCTAssertEqual(view.subviews.count, 1)
        link = nil
        XCTAssertTrue(view.subviews.isEmpty)
        withExtendedLifetime(link) {}
    }

    #if !os(visionOS)
        func testScreenContextTicks() throws {
            #if canImport(UIKit)
                let screen = UIScreen.main
            #else
                guard let screen = NSScreen.screens.first else {
                    throw XCTSkip("no connected screen")
                }
            #endif
            let (link, recorder) = makeRecordedLink(context: .screen(screen))
            waitForFrames(3, on: recorder)
            let main = DisplayLink()
            XCTAssertTrue(link.subscription === main.subscription)
            withExtendedLifetime((link, main)) {}
        }
    #endif

    #if !canImport(UIKit) && canImport(AppKit)
        func testDisconnectedDisplayIsNotConnected() {
            XCTAssertFalse(Display(id: CGDirectDisplayID.max).isConnected)
        }
    #endif

    func testViewAndMainOnTheSameDisplayShareOneSystemLink() throws {
        let window = try makeWindow()
        let view = PlatformView()
        window.contentView.addSubview(view)
        let bound = DisplayLink(context: .view(view))
        let main = DisplayLink()
        XCTAssertTrue(bound.subscription === main.subscription)
        XCTAssertEqual(SharedDisplayLink.links.count, 1)
        withExtendedLifetime((bound, main)) {}
    }
}
