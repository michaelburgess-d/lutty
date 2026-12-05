import AVFoundation
import LuttyCore
import SwiftUI

/// The Record tab's left-hand column (plan 82): the Capture · Composite · Stream bar, then the subtab's stage. For
/// Capture that is the chosen layout with the live camera in its slot while setting up, the countdown, the
/// recording's status while recording, and the take's player afterwards. Every control is in the inspector.
struct RecordStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        VStack(spacing: 0) {
            RecordSubtabBar(record: record)
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            Group {
                switch record.section {
                case .capture:
                    if record.phase == .review, let review = record.review {
                        RecordReviewStage(record: record, review: review)
                    } else if record.phase == .recording || record.phase == .finalising {
                        RecordingStatusStage(record: record)
                    } else {
                        RecordSetupStage(record: record)
                    }
                case .composite:
                    CompositeStage(workspace: workspace, record: record, composite: record.composite)
                case .stream:
                    RecordComingSoon(
                        symbol: "dot.radiowaves.left.and.right",
                        title: "Stream",
                        message: "Show your composition live on a virtual display you can share into Zoom, Teams, "
                            + "Meet and other calls. Coming soon.",
                        take: nil)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(LuttyTheme.canvas)
        .onAppear { record.setStageVisible(true) }
        .onDisappear { record.setStageVisible(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.record.stage")
    }
}

/// Capture · Composite · Stream. A red dot on Capture shows a recording running, wherever you are in the tab.
struct RecordSubtabBar: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(RecordSection.allCases) { section in
                let selected = record.section == section
                let active = section == .capture && record.isRecording
                Button {
                    record.section = section
                } label: {
                    HStack(spacing: 6) {
                        Text(section.title)
                            .font(LuttyTheme.bodyFont.weight(selected ? .semibold : .regular))
                        if active {
                            Circle().fill(Color.red).frame(width: 7, height: 7).accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background { if selected { LuttyTheme.optionSurface(selected: true, cornerRadius: 6) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(section.title + (active ? ", recording" : ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("lutty.record.subtab.\(section.rawValue)")
                .optionTooltip(section.title, detail: section.detail, action: section.shortcut)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Record subtabs")
    }
}

/// Setting up: the chosen layout drawn as its slots, the live camera in the camera slot, and the countdown.
private struct RecordSetupStage: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        VStack(spacing: 12) {
            RecordLayoutPreview(record: record)
                .overlay {
                    if case .countdown(let count) = record.phase {
                        countdown(count)
                    } else if record.phase == .preparing || record.phase == .starting {
                        ProgressView(record.phase == .starting ? "Starting…" : "Checking permissions…")
                            .padding(16)
                            .background(LuttyTheme.inspector.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            hint
        }
        .padding(22)
    }

    private func countdown(_ count: Int) -> some View {
        VStack(spacing: 10) {
            Text("\(count)")
                .font(.system(size: 96, weight: .bold).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
            Button("Cancel", action: record.cancelCountdown)
                .keyboardShortcut(.cancelAction)
                .accessibilityHint("Stops the countdown without recording.")
        }
        .padding(24)
        .background(LuttyTheme.inspector.opacity(0.9), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording starts in \(count)")
    }

    @ViewBuilder private var hint: some View {
        let keys = LuttySettings.shared.shortcuts.bindings(for: .startRecording).first?.display
        Text(record.hasAnySource
             ? "\(record.layoutName) layout. Press Record\(keys.map { " (\($0))" } ?? "") to start after a "
                + "3-second countdown. Lutty’s own windows are left out of the screen recording."
             : "Choose a camera, microphone or screen in Sources. Any of them can be None.")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The chosen layout's slots on a 16:9 canvas, labelled with their sources. The live composite comes with Composite
/// (plan 80); here the camera slot shows the live camera and the others show what will fill them.
struct RecordLayoutPreview: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject private var preview: RecordCameraPreview

    init(record: RecordWorkspace) {
        self.record = record
        _preview = ObservedObject(wrappedValue: record.cameraPreview)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = Self.fit(geometry.size)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.black)
                ForEach(record.layoutSlots(in: size)) { slot in
                    slotView(slot)
                        .frame(width: max(1, slot.rect.width), height: max(1, slot.rect.height))
                        .offset(x: slot.rect.minX, y: slot.rect.minY)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(LuttyTheme.divider) }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Layout preview")
        .accessibilityValue("\(record.layoutName): " + record.layoutSlots(in: CGSize(width: 16, height: 9))
            .map { $0.filled ? $0.title : "\($0.title), empty" }.joined(separator: ", ")
            + (preview.failure.map { ". \($0)" } ?? ""))
    }

    private static func fit(_ size: CGSize) -> CGSize {
        let width = min(size.width, size.height * 16 / 9)
        return CGSize(width: max(1, width), height: max(1, width * 9 / 16))
    }

    @ViewBuilder private func slotView(_ slot: RecordLayoutSlot) -> some View {
        let showsCamera = slot.isCamera && preview.deviceID != nil
        ZStack {
            if showsCamera, let failure = preview.failure {
                Rectangle().fill(LuttyTheme.inspector)
                VStack(spacing: 4) {
                    Image(systemName: "video.slash").font(.system(size: 18))
                    Text(failure).font(LuttyTheme.secondaryFont).multilineTextAlignment(.center).lineLimit(3)
                }
                .foregroundStyle(.yellow)
                .padding(6)
                .accessibilityElement(children: .combine)
            } else if showsCamera {
                RecordCameraPreviewView(session: preview.session)
            } else {
                Rectangle().fill(slot.filled ? LuttyTheme.raised : LuttyTheme.inspector)
                VStack(spacing: 4) {
                    Image(systemName: slot.symbol).font(.system(size: 18))
                    Text(slot.title).font(LuttyTheme.secondaryFont).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(slot.filled ? LuttyTheme.primary : LuttyTheme.secondary)
                .padding(4)
            }
        }
        .clipShape(RecordSlotShape(shape: slot.shape))
        .overlay { RecordSlotShape(shape: slot.shape).stroke(LuttyTheme.divider, lineWidth: 1) }
    }
}

/// A layout slot's outline: rectangle, rounded rectangle (corner as a fraction of the shorter side) or circle.
struct RecordSlotShape: Shape {
    let shape: RecordLayoutSlot.Shape

    func path(in rect: CGRect) -> Path {
        switch shape {
        case .rectangle: Path(rect)
        case .rounded(let fraction):
            Path(roundedRect: rect, cornerRadius: max(0, fraction) * min(rect.width, rect.height))
        case .circle: Path(ellipseIn: rect)
        }
    }
}

/// While recording: the time, the sources being recorded and any faults. The preview is off, since you are
/// presenting elsewhere; Stop and Mark are in the inspector, the floating strip and the menu bar.
private struct RecordingStatusStage: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                if record.phase == .finalising {
                    ProgressView().controlSize(.small)
                    Text("Finishing files…").font(LuttyTheme.sectionFont)
                } else {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
                    Text("Recording").font(LuttyTheme.sectionFont)
                }
            }
            Text(record.elapsedText)
                .font(.system(size: 54, weight: .semibold).monospacedDigit())
                .accessibilityLabel("Elapsed")
                .accessibilityValue(record.elapsedText)
            if let level = record.micLevel {
                RecordLevelMeter(reading: level).frame(maxWidth: 260)
            }
            Text(sourcesText)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            if let minutes = record.minutesLeftText {
                Text(minutes).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
            if let warning = record.diskWarning {
                Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.yellow)
                    .font(LuttyTheme.secondaryFont)
            }
            ForEach(record.faults) { fault in
                Label(fault.message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .font(LuttyTheme.secondaryFont)
            }
            if record.cueCount > 0 {
                let detail = record.lastCueFeedback.map { " · Last: \($0)" } ?? ""
                Text("\(record.cueCount) \(record.cueCount == 1 ? "cue" : "cues")\(detail)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            } else if !record.marks.isEmpty {
                Text("\(record.marks.count) \(record.marks.count == 1 ? "mark" : "marks")")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var sourcesText: String {
        var parts: [String] = []
        if let camera = record.selectedCamera { parts.append("Camera: \(camera.name)") }
        if let microphone = record.selectedMicrophone { parts.append("Microphone: \(microphone.name)") }
        if record.screen != .none { parts.append(record.systemAudio ? "Screen with system audio" : "Screen") }
        return parts.joined(separator: " · ")
    }
}

/// Composite and Stream until plans 80 and 83 arrive. After a take, says where it is saved.
private struct RecordComingSoon: View {
    let symbol: String
    let title: String
    let message: String
    let take: RecordTakeSummary?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(title).font(LuttyTheme.titleFont).accessibilityAddTraits(.isHeader)
            Text(message)
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .frame(maxWidth: 440)
            if let take {
                Text("Your latest recording, \(take.title) of “\(take.name)”, is saved in its session folder. It "
                     + "will open here already in sync.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: 440)
            }
        }
        .multilineTextAlignment(.center)
        .padding(22)
        .accessibilityElement(children: .combine)
    }
}

/// The microphone level: RMS as the bar, peak as a tick, red when clipping. VoiceOver reads the level in decibels.
struct RecordLevelMeter: View {
    let reading: RecordAudioMeterReading?
    private static let floor: Float = -60

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.inspector)
                Capsule()
                    .fill(clipping ? Color.red : (rms > 0.85 ? Color.yellow : Color.green))
                    .frame(width: width * CGFloat(rms))
                Rectangle()
                    .fill(LuttyTheme.primary)
                    .frame(width: 2)
                    .offset(x: max(0, width * CGFloat(peak) - 2))
                    .opacity(peak > 0 ? 1 : 0)
            }
        }
        .frame(height: 8)
        .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
        .animation(.linear(duration: 0.05), value: rms)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue(accessibilityValue)
    }

    private var clipping: Bool { reading?.isClipping ?? false }
    private var rms: Double { Self.fraction(reading?.rmsDBFS) }
    private var peak: Double { Self.fraction(reading?.peakDBFS) }

    private static func fraction(_ dbfs: Float?) -> Double {
        guard let dbfs, dbfs.isFinite else { return 0 }
        return Double(min(1, max(0, (dbfs - floor) / -floor)))
    }

    private var accessibilityValue: String {
        guard let reading, reading.peakDBFS > Self.floor else { return "Silent" }
        return "\(Int(reading.rmsDBFS.rounded())) decibels" + (clipping ? ", clipping" : "")
    }
}
