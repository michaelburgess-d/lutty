import AppKit
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Compact popover anchored to the transport timecode readout, triggered via **Go to Time…**
/// in the transport contextual menu or Command Palette.
@MainActor
struct GoToTimePopover: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var input = ValueBox<String>("")
    @StateObject private var errorMessage = ValueBox<String?>(nil)
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack {
                Text("Go to Time")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
                Text(workspace.grade.timeline.hasEdits ? "In your edited video" : "In the clip")
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }

            HStack(spacing: 6) {
                TextField("12.5 or 00:12:34.500", text: $input.value)
                    .textFieldStyle(.plain)
                    .font(LuttyTheme.secondaryFont.monospaced())
                    .monospacedDigit()
                    .focused($fieldFocused)
                    .padding(.horizontal, 8)
                    .frame(height: LuttyTheme.formControlHeight)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .fill(LuttyTheme.canvas)
                    }
                    .onSubmit { performSeek(openFinder: false) }
                    .accessibilityLabel("Time to go to")
                    .accessibilityIdentifier("lutty.transport.goToTime.input")

                Button("Go") {
                    performSeek(openFinder: false)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                .optionTooltip("Go to Time", detail: "Shows this time in the preview.")
            }

            if let error = errorMessage.value {
                Text(error)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Type seconds, or minutes and seconds such as 5:40.")
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }

            HStack(spacing: 6) {
                Button("Find Frames Here…") {
                    performSeek(openFinder: true)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Find Frames Here", detail: "Goes to this time and looks for still pictures around it.")

                Spacer(minLength: 4)

                Button("Cancel") {
                    workspace.goToTimePresented = false
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Cancel", detail: "Closes this and leaves the playhead where it is.")
            }
        }
        .padding(12)
        .frame(width: 276)
        .background(LuttyTheme.popoverSurface)
        .onAppear {
            input.value = FrameSearch.timecode(max(0, workspace.playhead))
            errorMessage.value = nil
            fieldFocused = true
        }
    }

    private func performSeek(openFinder: Bool) {
        let trimmed = input.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage.value = "Enter a time such as 62.5 or 05:40.375."
            return
        }
        do {
            let seconds = try FrameSearch.seconds(trimmed)
            let clamped = min(max(0, seconds), max(0, workspace.duration))
            workspace.stopTransport()
            workspace.scrub(to: clamped, precise: true)
            errorMessage.value = nil
            workspace.goToTimePresented = false
            if openFinder {
                workspace.openFrameFinder(initialMode: .time, initialTime: clamped)
            }
        } catch {
            errorMessage.value = FailureText.plainReason(for: error)
        }
    }
}
