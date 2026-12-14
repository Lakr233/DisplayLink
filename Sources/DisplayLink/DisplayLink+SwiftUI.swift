import SwiftUI

public extension View {
    func onDisplayLink(
        preferredFrameRateRange: DisplayLinkFrameRateRange = .default,
        isPaused: Bool = false,
        perform action: @escaping @MainActor (DisplayLinkFrame) -> Void,
    ) -> some View {
        background(
            DisplayLinkHost(preferredFrameRateRange: preferredFrameRateRange, isPaused: isPaused, action: action)
                .allowsHitTesting(false),
        )
    }
}

@MainActor
private final class HostView: PlatformView, DisplayLinkDelegate {
    var action: @MainActor (DisplayLinkFrame) -> Void = { _ in }
    lazy var link: DisplayLink = {
        let link = DisplayLink(context: .view(self))
        link.delegate = self
        return link
    }()

    func displayLink(_: DisplayLink, didUpdate frame: DisplayLinkFrame) {
        action(frame)
    }
}

@MainActor
private struct DisplayLinkHost {
    let preferredFrameRateRange: DisplayLinkFrameRateRange
    let isPaused: Bool
    let action: @MainActor (DisplayLinkFrame) -> Void

    @discardableResult
    private func apply(to view: HostView) -> HostView {
        view.action = action
        view.link.preferredFrameRateRange = preferredFrameRateRange
        view.link.isPaused = isPaused
        return view
    }
}

#if canImport(UIKit)
    extension DisplayLinkHost: UIViewRepresentable {
        func makeUIView(context _: Context) -> HostView {
            apply(to: HostView())
        }

        func updateUIView(_ view: HostView, context _: Context) {
            apply(to: view)
        }
    }
#else
    extension DisplayLinkHost: NSViewRepresentable {
        func makeNSView(context _: Context) -> HostView {
            apply(to: HostView())
        }

        func updateNSView(_ view: HostView, context _: Context) {
            apply(to: view)
        }
    }
#endif
