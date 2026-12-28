import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Live view, the exposure row and the shutter. Return sends the latest shot on its way.
struct ShootView: View {
    @ObservedObject var desk: CameraDesk
    @ObservedObject var shoot: DeskShoot
    @ObservedObject var live: DeskLiveFeed

    var body: some View {
        VStack(spacing: 0) {
            stage.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !shoot.isVideo {
                HStack {
                    LuttyPicker("Capture", selection: $shoot.sequence,
                                choices: SonySequence.allCases.map { LuttyChoice($0, $0.title) }, showsTitle: true)
                        .disabled(shoot.isTaking)
                    if let text = shoot.sequenceProgress {
                        Text(text)
                        Button("Cancel", action: shoot.cancelGroup)
                    } else {
                        if shoot.groupIDs.count > 1 {
                            LuttyPicker("Deliver frame", selection: Binding(get: { shoot.groupIndex }, set: shoot.chooseFrame),
                                        choices: shoot.groupIDs.indices.map { LuttyChoice($0, "\($0 + 1) of \(shoot.groupIDs.count)") },
                                        showsTitle: true)
                        } else {
                            Text(shoot.sequence.setup).foregroundStyle(.secondary)
                        }
                        if let folder = shoot.groupFolder {
                            Button("Show Originals") { NSWorkspace.shared.open(folder) }
                        }
                    }
                }.font(.callout)
            }
            exposure.disabled(shoot.sequenceProgress != nil)
            if shoot.isVideo { video }
            DeskLookRow(desk: desk, photo: shoot.lookPhoto).padding(.top, 8)
            DeskBar(desk: desk, handover: desk.handover, hasTarget: shoot.latest != nil) { latest }
            DeskHints(text: "Space photo   R record   ↑ ↓ look   " + (shoot.latest == nil ? "" : "↩ \(desk.destination.title(count: 1))   ") + (CameraDesk.tabSwitchesScreen ? "Tab pick   " : "") + "Esc leave")
        }
    }

    // MARK: The live picture

    private var stage: some View {
        ZStack {
            DeskLiveView(feed: live, mark: shoot.focusMark) { shoot.focus(x: $0, y: $1) }
                .opacity(live.isFlowing || desk.connection == .reconnecting ? 1 : 0.35)
            if let comparison = shoot.comparison {
                VStack {
                    Image(nsImage: comparison).resizable().scaledToFit()
                    Button("Back to Live View") { shoot.comparison = nil }
                }.background(.black)
            } else if let proof = shoot.proof {
                Image(decorative: proof, scale: 2).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LuttyTheme.canvas)
                    .accessibilityLabel("The photo you just took")
            }
            if let waiting {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(waiting).font(LuttyTheme.bodyFont.weight(.medium))
                }
                .padding(18)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius))
                .foregroundStyle(.white)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("lutty.camera.liveState")
            }
        }
        .overlay(alignment: .topLeading) { topNotes }
        .overlay(alignment: .bottom) { messageView }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var waiting: String? {
        if desk.connection == .reconnecting { return "Reconnecting… Your shots are safe on the card." }
        if desk.connection == .connecting { return "Connecting to the camera…" }
        return live.isFlowing || shoot.proof != nil ? nil : "Waiting for live view…"
    }

    @ViewBuilder private var topNotes: some View {
        VStack(alignment: .leading, spacing: 0) {
            if shoot.isRecording {
                HStack(spacing: 6) {
                    Circle().fill(LuttyTheme.live).frame(width: 8, height: 8)
                    Text(shoot.status?.recordedSeconds.map(DeskReadout.recordingTime) ?? "Recording").fontWeight(.semibold)
                }
                .modifier(DeskOverPicture())
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Recording")
            }
            if desk.look.cube != nil, shoot.proof == nil {
                Text("Preview of \(desk.look.title). The camera's own files stay clean.").modifier(DeskOverPicture())
            }
        }
    }

    @ViewBuilder private var messageView: some View {
        if let message = shoot.message {
            HStack(spacing: 8) {
                Image(systemName: message.isProblem ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(message.isProblem ? LuttyTheme.warning : LuttyTheme.accent)
                    .accessibilityHidden(true)
                Text(message.text).fixedSize(horizontal: false, vertical: true)
            }
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
            .frame(maxWidth: 520)
            .padding(12)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lutty.camera.message")
        }
    }

    // MARK: Exposure

    private var exposure: some View {
        HStack(spacing: 8) {
            LuttySegments(title: "Photo or video", selection: Binding(get: { shoot.isVideo }, set: { shoot.setMode($0 ? .movie : .photo) }),
                          choices: [LuttyChoice(false, "Photo"), LuttyChoice(true, "Video")], showsTitle: true,
                          detail: { $0 ? "The camera records video." : "The camera takes photos." })
                .frame(width: 118)
                .accessibilityIdentifier("lutty.camera.kind")
            LuttyPicker("Exposure mode", selection: Binding<ShootingMode.Program?>(
                get: { shoot.status?.mode?.program },
                set: { program in
                    if let program, let kind = shoot.status?.mode?.kind { shoot.setMode(kind, program) }
                }), choices: ShootingMode.Program.allCases.map { LuttyChoice(Optional($0), Self.title($0)) }, showsTitle: false)
                .fixedSize()
                .optionTooltip("Exposure Mode", detail: "Who sets shutter speed and aperture: you, the camera, or both.")
                .accessibilityIdentifier("lutty.camera.program")
            ForEach(DeskShoot.row, id: \.self) { setting in control(setting) }
            Spacer(minLength: 4)
            shutter
        }
        .luttyDisabled(reason: notReady, title: "Exposure")
        .padding(.horizontal, 14)
        .frame(height: 40)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.camera.exposure")
    }

    static func title(_ program: ShootingMode.Program) -> String {
        switch program {
        case .automatic: "Intelligent"
        case .p: "P"
        case .a: "A"
        case .s: "S"
        case .m: "M"
        }
    }

    @ViewBuilder private func control(_ setting: CameraSetting) -> some View {
        if let state = shoot.status?[setting] {
            let value = shoot.pending[setting] ?? state.value
            let isLocked = shoot.locked.contains(setting) || state.allowed.isEmpty
            let values = state.allowed.contains(value) ? state.allowed : [value] + state.allowed
            LuttyPicker(setting.title, selection: Binding(get: { value }, set: { shoot.set(setting, to: $0) }),
                        choices: values.map { LuttyChoice($0, DeskReadout.value(setting, $0)) }, showsTitle: false,
                        disabledReason: isLocked ? "The camera sets this in the current exposure mode." : nil)
                .monospacedDigit()
                .fixedSize()
                .optionTooltip(setting.title, detail: "The values the camera offers now.")
                .accessibilityIdentifier("lutty.camera.setting.\(setting.rawValue)")
        }
    }

    private var notReady: String? {
        switch desk.connection {
        case .ready: nil
        case .connecting: "Lutty is still connecting to the camera."
        case .reconnecting: "Wait until the camera is connected again."
        case .none, .failed, .released: "Connect the camera first."
        }
    }

    private var unsendable: String? {
        if shoot.isSendingLook { return "The look is on its way to the camera." }
        if shoot.isRecording { return "Stop recording to send a look." }
        return desk.look.cube == nil ? "Choose a look below first." : nil
    }

    private var isShutterFirst: Bool { shoot.latest == nil && !shoot.isRecording }

    private var shutter: some View {
        Button { shoot.isVideo ? shoot.toggleRecording() : shoot.takePhoto() } label: {
            HStack(spacing: 6) {
                if shoot.isTaking || shoot.isBusyWithVideo {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: shoot.isRecording ? "stop.fill" : shoot.isVideo ? "record.circle" : "camera.aperture")
                        .foregroundStyle(isShutterFirst ? LuttyTheme.accentInk : shoot.isVideo ? LuttyTheme.live : LuttyTheme.primary)
                }
                Text(shoot.isRecording ? "Stop" : shoot.isVideo ? "Record" : "Take Photo").font(LuttyTheme.secondaryFont.weight(.semibold))
            }
            .frame(minWidth: 88)
        }
        .buttonStyle(LuttyButtonStyle(prominent: isShutterFirst))
        .fixedSize()
        .optionTooltip(shoot.isVideo ? "Record" : "Take Photo",
                       detail: shoot.isVideo ? "Start or stop recording." : "Focus and take a photo. The camera's own button works too.",
                       key: ControlKey.camera(shoot.isVideo ? .record : .shutter))
        .accessibilityLabel(shoot.isRecording ? "Stop Recording" : shoot.isVideo ? "Record" : "Take Photo")
        .accessibilityIdentifier("lutty.camera.shutter")
    }

    // MARK: Video

    private var video: some View {
        HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { shoot.isLogOn }, set: { shoot.setLog($0) })) {
                Text("S-Log3").font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .toggleStyle(LuttyToggleStyle())
            .fixedSize()
            .optionTooltip("S-Log3", detail: "Record flat footage with the most light and colour to work with later.")
            .accessibilityIdentifier("lutty.camera.log")
            Button(action: shoot.sendLook) {
                Label(shoot.isSendingLook ? "Sending…" : "Send Look to Camera", systemImage: "camera.filters")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .luttyDisabled(reason: unsendable, title: "Send Look to Camera")
            .optionTooltip("Send Look to Camera", detail: "Put \(desk.look.cube == nil ? "the chosen look" : desk.look.title) in an empty slot, so the camera's screen shows it while it records S-Log3.")
            .accessibilityIdentifier("lutty.camera.sendLook")
            Text(desk.look.cube == nil ? "Choose a look below to send it." : shoot.isLogOn ? "The camera records flat S-Log3. The look is only for its screen." : "Turn on S-Log3 to see the look on the camera's screen.")
                .font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .luttyDisabled(reason: notReady, title: "Video")
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    // MARK: The latest shot

    @ViewBuilder private var latest: some View {
        if let shot = shoot.latest {
            HStack(spacing: 8) {
                if let proof = shot.proof {
                    Image(decorative: proof, scale: 2).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 48, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text((shot.name as NSString).deletingPathExtension).font(LuttyTheme.captionFont.weight(.medium)).lineLimit(1)
                    Text(shot.isClip ? "On the card" : shot.file != nil ? "Ready" : shot.failure == nil ? "Copying…" : "Only a small version")
                        .font(LuttyTheme.captionFont).foregroundStyle(shot.failure == nil ? LuttyTheme.secondary : LuttyTheme.warning).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(shot.isClip ? "Latest clip" : "Latest photo")
            .accessibilityIdentifier("lutty.camera.latest")
        }
    }
}
