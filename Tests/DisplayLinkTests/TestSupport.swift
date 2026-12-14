@testable import DisplayLink
import XCTest
#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
final class FrameRecorder: DisplayLinkDelegate {
    private(set) var frames: [DisplayLinkFrame] = []
    private(set) var calledOffMainThread = false
    var onFrame: ((DisplayLink, DisplayLinkFrame) -> Void)?

    var count: Int {
        frames.count
    }

    func displayLink(_ displayLink: DisplayLink, didUpdate frame: DisplayLinkFrame) {
        if !Thread.isMainThread {
            calledOffMainThread = true
        }
        frames.append(frame)
        onFrame?(displayLink, frame)
    }
}

class DisplayLinkTestCase: XCTestCase {
    @MainActor private static var openWindows: [TestWindow] = []

    override func tearDown() {
        MainActor.assumeIsolated {
            Self.openWindows.forEach { $0.close() }
            Self.openWindows.removeAll()
            SharedDisplayLink.isSuspended = false
            SharedDisplayLink.lastRebind = 0
            SharedDisplayLink.makePlatformLink = PlatformLink.init
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let leaked = MainActor.assumeIsolated { !SharedDisplayLink.links.isEmpty }
        XCTAssertFalse(leaked, "the test leaked a display link")
        super.tearDown()
    }

    @MainActor
    func makeRecordedLink(
        context: DisplayLinkContext = .main,
        range: DisplayLinkFrameRateRange = .default,
    ) -> (DisplayLink, FrameRecorder) {
        let recorder = FrameRecorder()
        let link = DisplayLink(context: context, preferredFrameRateRange: range)
        link.delegate = recorder
        return (link, recorder)
    }

    @MainActor
    func countFrames(in stream: AsyncStream<DisplayLinkFrame>) -> Task<Int, Never> {
        Task { @MainActor in
            var count = 0
            for await _ in stream {
                count += 1
            }
            return count
        }
    }

    @MainActor
    func spinMainRunLoop(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    @MainActor
    @discardableResult
    func spinMainRunLoop(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                return false
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return true
    }

    @MainActor
    func waitForFrames(
        _ frames: Int = 1,
        on recorder: FrameRecorder,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        let target = recorder.count + frames
        let arrived = spinMainRunLoop(timeout: timeout) { recorder.count >= target }
        XCTAssertTrue(arrived, "expected \(frames) more frame(s), got \(recorder.count - target + frames)", file: file, line: line)
    }

    @MainActor
    func assertNoFrames(
        on recorder: FrameRecorder,
        for seconds: TimeInterval = 0.2,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) {
        spinMainRunLoop(for: 0.05)
        let before = recorder.count
        spinMainRunLoop(for: seconds)
        XCTAssertEqual(recorder.count, before, "received frames while it should be quiet", file: file, line: line)
    }

    @MainActor
    func makeWindow() throws -> TestWindow {
        let window = try TestWindow()
        Self.openWindows.append(window)
        return window
    }
}

@MainActor
final class TestWindow {
    #if canImport(UIKit)
        let window: UIWindow

        init() throws {
            guard let application = (UIApplication.self as AnyObject).value(forKey: "sharedApplication") as? UIApplication,
                  let scene = application.connectedScenes.first as? UIWindowScene
            else { throw XCTSkip("needs an app-hosted test run") }
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
            window.isHidden = false
        }

        var contentView: UIView {
            window
        }

        func close() {
            window.isHidden = true
            window.subviews.forEach { $0.removeFromSuperview() }
        }
    #else
        let window: NSWindow
        let contentView: NSView

        init() throws {
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
            window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = content
            window.orderFront(nil)
            contentView = content
        }

        func close() {
            contentView.subviews.forEach { $0.removeFromSuperview() }
            window.orderOut(nil)
        }
    #endif
}
