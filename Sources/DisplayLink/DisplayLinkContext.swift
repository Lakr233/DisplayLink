#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
public struct DisplayLinkContext {
    private enum Mode {
        case main
        case screen(Display)
        case view
    }

    private let mode: Mode
    private(set) weak var view: PlatformView?

    public static var main: DisplayLinkContext {
        .init(mode: .main)
    }

    #if canImport(UIKit)

        public static func view(_ view: UIView) -> DisplayLinkContext {
            .init(mode: .view, view: view)
        }

        #if !os(visionOS)
            public static func screen(_ screen: UIScreen) -> DisplayLinkContext {
                .init(mode: .screen(screen))
            }
        #endif
    #elseif canImport(AppKit)

        public static func view(_ view: NSView) -> DisplayLinkContext {
            .init(mode: .view, view: view)
        }

        public static func screen(_ screen: NSScreen) -> DisplayLinkContext {
            .init(mode: .screen(Display(screen)))
        }
    #endif

    var display: Display? {
        switch mode {
        case .main: Display.primary
        case let .screen(display): display.isConnected ? display : nil
        case .view: view.flatMap(Display.showing)
        }
    }
}

@MainActor
final class WindowAnchor: PlatformView {
    private let onWindowChange: @MainActor () -> Void

    init(attachingTo host: PlatformView, onWindowChange: @escaping @MainActor () -> Void) {
        self.onWindowChange = onWindowChange
        super.init(frame: host.bounds)
        isHidden = true
        #if canImport(UIKit)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        #else
            autoresizingMask = [.width, .height]
            setAccessibilityElement(false)
        #endif
        host.addSubview(self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    #if canImport(UIKit)
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange()
        }
    #else
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange()
        }
    #endif
}
