import AppKit
import SwiftUI

/// Reports when the window behind a view appears or disappears. `MenuBarExtra` keeps its
/// window alive between openings, so `onAppear` alone does not tell when the popover closes.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView(onChange: onChange) }
    func updateNSView(_ view: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        private let onChange: @MainActor (Bool) -> Void
        private var isShown = false

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Not used from a nib") }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            NotificationCenter.default.removeObserver(self)
            guard let newWindow else {
                update(false)
                return
            }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(occlusionChanged),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: newWindow
            )
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            occlusionChanged()
        }

        @objc private func occlusionChanged() {
            update(window?.occlusionState.contains(.visible) == true)
        }

        private func update(_ visible: Bool) {
            guard visible != isShown else { return }
            isShown = visible
            onChange(visible)
        }
    }
}
