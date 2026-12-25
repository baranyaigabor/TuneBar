import AppKit
import SwiftUI

/// Reports scrolling over a view as a share of the slider's range. SwiftUI has no scroll
/// event API on macOS 15. Every other event passes through to the views below.
struct ScrollCatcher: NSViewRepresentable {
    var isEnabled = true
    let onScroll: (Float) -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.isEnabled = isEnabled
        view.onScroll = onScroll
    }

    final class CatcherView: NSView {
        var isEnabled = true
        var onScroll: (Float) -> Void = { _ in }
        /// A trackpad gesture belongs to whichever view it started on, until the fingers lift.
        private var ownsGesture = false

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isEnabled, NSApp.currentEvent?.type == .scrollWheel else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            let scroll = ScrollAdjustment(event)
            if event.phase.contains(.mayBegin) || event.phase.contains(.began) || event.phase.isEmpty && event.momentumPhase.isEmpty {
                ownsGesture = scroll.isHorizontal || !isInsideScrollingList
            }
            guard ownsGesture else {
                super.scrollWheel(with: event)
                return
            }
            // Momentum would keep changing the volume after the fingers lift.
            if event.momentumPhase.isEmpty, scroll.fraction != 0 { onScroll(scroll.fraction) }
        }

        /// Vertical scrolling moves the list instead of the slider when there is more to see.
        private var isInsideScrollingList: Bool {
            guard let scrollView = enclosingScrollView, let document = scrollView.documentView else { return false }
            return document.frame.height > scrollView.contentView.bounds.height + 1
        }
    }
}
