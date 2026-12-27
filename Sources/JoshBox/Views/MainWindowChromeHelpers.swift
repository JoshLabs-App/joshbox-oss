import AppKit
import SwiftUI

struct WindowMinSizeConfigurator: NSViewRepresentable {
    let minWidth: CGFloat
    let minHeight: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.contentMinSize = NSSize(width: minWidth, height: minHeight)
                window.minSize = NSSize(width: minWidth, height: minHeight)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            let target = NSSize(width: minWidth, height: minHeight)
            if window.contentMinSize != target {
                window.contentMinSize = target
                window.minSize = target
            }
        }
    }
}

struct ResizeCursorArea: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeCursorNSView {
        ResizeCursorNSView()
    }

    func updateNSView(_ nsView: ResizeCursorNSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }

    final class ResizeCursorNSView: NSView {
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }
    }
}
