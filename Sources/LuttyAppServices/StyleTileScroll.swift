import AppKit
import SwiftUI
import LuttyDesignSystem

/// Consumes scrolling only while an adjustable style tile is under the pointer.
package struct StyleTileScroll: NSViewRepresentable {
    package let active: Bool
    package let adjust: (Double) -> Void

    package func makeNSView(context: Context) -> Region { Region() }

    package func updateNSView(_ view: Region, context: Context) {
        view.adjust = adjust
        view.active = active
    }

    package static func dismantleNSView(_ view: Region, coordinator: ()) {
        view.active = false
    }

    package final class Region: NSView {
        package var adjust: ((Double) -> Void)?
        package var active = false { didSet { updateMonitor() } }
        private var monitor: Any?
        private var beganHere = false
        private var capturesGesture: Bool?

        package override func hitTest(_ point: NSPoint) -> NSView? { nil }

        package override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitor()
        }

        private func updateMonitor() {
            if active, window != nil {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    guard let self, self.active, self.window === event.window,
                          self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                    return self.consume(event) ? nil : event
                }
            } else if let monitor {
                beganHere = false
                capturesGesture = nil
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func consume(_ event: NSEvent) -> Bool {
            if !event.momentumPhase.isEmpty {
                return capturesGesture == true
            }
            let dy = event.scrollingDeltaY
            let dx = event.scrollingDeltaX
            if !event.phase.isEmpty {
                if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                    beganHere = true
                    capturesGesture = nil
                }
                guard beganHere else { return false }
                if capturesGesture == nil, dx != 0 || dy != 0 {
                    capturesGesture = dy != 0 && abs(dy) >= abs(dx)
                }
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                    beganHere = false
                }
                guard capturesGesture == true else { return false }
            } else if dy == 0 || abs(dy) < abs(dx) {
                return false
            }
            if dy != 0 { adjust?(Double(dy) / (event.hasPreciseScrollingDeltas ? 320 : 20)) }
            return true
        }
    }

    package init(active: Bool, adjust: @escaping (Double) -> Void) {
        self.active = active
        self.adjust = adjust
    }
}
