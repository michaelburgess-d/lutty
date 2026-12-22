import AppKit
import LuttyCore
import SwiftUI
import LuttyRecord

/// Shared AppKit key-down monitor view backing both `ShortcutRecorder` and `GlobalCueRecorder`.
/// Captures non-repeat keyDown events in its hosting window and cleans up its local event monitor on detach.
final class KeyChordRecorderNSView: NSView {
    var onKeyDown: ((NSEvent) -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window == self.window, !event.isARepeat else { return event }
            self.onKeyDown?(event)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Generic SwiftUI bridge around `KeyChordRecorderNSView` that cancels on Escape (`receive(nil)`)
/// and forwards decoded chords otherwise.
struct KeyChordRecorder<Chord>: NSViewRepresentable {
    let decode: (NSEvent, ShortcutChord?) -> Chord?
    let receive: (Chord?) -> Void

    func makeNSView(context: Context) -> KeyChordRecorderNSView {
        KeyChordRecorderNSView()
    }

    func updateNSView(_ view: KeyChordRecorderNSView, context: Context) {
        let decode = self.decode
        let receive = self.receive
        view.onKeyDown = { event in
            let logical = ShortcutRouter.chord(event, physical: false)
            if logical == ShortcutChord("escape") {
                receive(nil)
                return
            }
            if let chord = decode(event, logical) {
                receive(chord)
            }
        }
    }

    static func dismantleNSView(_ view: KeyChordRecorderNSView, coordinator: ()) {
        view.stop()
    }
}

/// Records an in-app `ShortcutChord` (logical or fixed physical key).
struct ShortcutRecorder: View {
    let physical: Bool
    let receive: (ShortcutChord?) -> Void

    var body: some View {
        KeyChordRecorder(
            decode: { event, logical in Self.chord(event, logical: logical, physical: physical) },
            receive: receive
        )
    }

    /// The keys `event` stands for as a shortcut. The command palette records with the same rule.
    static func chord(_ event: NSEvent, logical: ShortcutChord?, physical: Bool) -> ShortcutChord? {
        if logical?.isReserved == true { return logical }
        if !physical, let shifted = ShortcutRouter.shiftedSymbolChord(event),
           shifted.modifiers.contains(.command), shifted.key == "?" {
            return shifted
        }
        return ShortcutRouter.chord(event, physical: physical)
    }
}

/// Records a global recording-cue hot key (`RecordGlobalCueChord`).
struct GlobalCueRecorder: View {
    let receive: (RecordGlobalCueChord?) -> Void

    var body: some View {
        KeyChordRecorder(
            decode: { event, logical in
                if let logical {
                    return RecordGlobalCueChord(logical)
                }
                if let physical = ShortcutRouter.chord(event, physical: true) {
                    return RecordGlobalCueChord(physical)
                }
                return nil
            },
            receive: receive
        )
    }
}
