import Foundation

public enum SonySequence: String, CaseIterable, Codable, Sendable {
    case single, hdr, hdr5, clean, night, bestMoment = "best-moment", auto

    public var title: String {
        switch self {
        case .hdr: "HDR"
        case .hdr5: "HDR · 5"
        case .bestMoment: "Best moment"
        default: rawValue.capitalized
        }
    }

    public var setup: String {
        switch self {
        case .single: "Use Single drive."
        case .bestMoment: "Use Single drive for 8 successive shots."
        case .auto: "Single drive. Clean for high ISO in manual RAW, otherwise Single."
        default: "Set Single drive, RAW, M and fixed ISO. Leave the dials alone until transfer."
        }
    }

    func plan(_ camera: CameraStatus) throws -> (SonySequence, [Double]) {
        let manual = camera.mode?.program == .m && camera[.fileFormat]?.value.hasPrefix("raw") == true
            && Int(camera[.iso]?.value ?? "") != nil
        let mode: SonySequence = self == .auto
            ? (manual && (Int(camera[.iso]?.value ?? "") ?? 0) >= 1600 ? .clean : .single) : self
        guard camera.hasCard, !camera.isSending, camera.mode?.kind == .photo, camera[.drive]?.value == "single",
              manual || mode == .single || mode == .bestMoment else {
            throw CameraError.unsupported("Use photo mode with a card and FTP off. " + setup)
        }
        let stops: [Double] = switch mode {
        case .single, .auto: [0]
        case .hdr: [-2, 0, 2]
        case .hdr5: [-2, -1, 0, 1, 2]
        case .night: [0, -2, 0, -2, 0, -2, 0, -2]
        case .bestMoment, .clean: Array(repeating: 0, count: 8)
        }
        guard (camera.shotsRemaining ?? stops.count) >= stops.count else {
            throw CameraError.card("Make room for \(stops.count) pictures first.")
        }
        return (mode, stops)
    }
}

/// Local observation data. Names are relative to the transfer directory, so the whole group can move.
public struct SonyViewpoint: Codable, Sendable {
    public typealias Frame = CaptureManifest.Frame

    public let id: UUID
    public let mode: SonySequence
    public let model: String
    public let lens: String?
    public let frames: [Frame]
    public let missing: [String]

    public func originals(in folder: URL) -> [URL] {
        frames.flatMap { $0.files.map { folder.appending(path: $0) } }
    }
}

extension CameraSession {
    /// Own a fresh ledger. Ignore earlier card entries and reject extra presses.
    public func photograph(_ requested: SonySequence, into folder: URL,
                           progress: @escaping @Sendable (String) async -> Void = { _ in }) async throws -> SonyViewpoint {
        let events = try await startCapture(.init(folder: folder))
        let copies = Task {
            var files: [Int: [String]] = [:]
            for await event in events {
                if case .original(let shot, _, let copy) = event {
                    files[shot.id, default: []].append(copy.url.lastPathComponent)
                    await progress("Copied \(copy.url.lastPathComponent)")
                }
            }
            return files
        }
        do {
            let camera = status
            let (mode, stops) = try requested.plan(camera)
            try await exclusively { try await expose(stops, camera: camera, progress: progress) }
            await progress("Waiting for \(stops.count) originals…")
            let summary = try await finishCapture()
            let files = await copies.value
            try Task.checkCancellation()
            let shots = summary.shots.sorted { ($0.content?.createdUTC.milliseconds ?? 0, $0.id)
                < ($1.content?.createdUTC.milliseconds ?? 0, $1.id) }
            let expected = camera[.fileFormat]?.value.contains("+") == true ? 2 : 1
            guard summary.failures == 0, summary.missing.isEmpty, shots.count == stops.count,
                  shots.allSatisfy({ $0.content?.kind == .still && files[$0.id]?.count == expected }),
                  Set(files.values.flatMap { $0 }).count == expected * stops.count else {
                throw CameraError.card("Expected \(stops.count) complete shots. Received files for \(files.count). Check the card before retrying.")
            }
            let frames = try zip(shots, stops).map { shot, stop -> SonyViewpoint.Frame in
                guard let entry = shot.content, let urls = files[shot.id] else { throw CameraError.closed }
                return .init(id: RollItem.id(name: entry.stem, taken: entry.created), utcMilliseconds: Int64(clamping: entry.createdUTC.milliseconds),
                             files: urls, stops: stop, motion: nil)
            }
            let group = SonyViewpoint(id: UUID(), mode: mode, model: camera.model, lens: camera.lens, frames: frames,
                                      missing: ["tracking", "calibration", "motion"] + (camera.lens == nil ? ["lens"] : []))
            let view = CaptureManifest.Viewpoint(id: group.id.uuidString, model: group.model, lens: group.lens,
                                                 sequence: mode, frames: frames, missing: group.missing)
            _ = try CaptureManifest(id: group.id, viewpoints: [view]).save(in: folder)
            return group
        } catch {
            let pending = [capture?.proofs, capture?.listing, capture?.pulling]
            stopCapture()
            for worker in pending { await worker?.value }
            _ = await copies.value
            throw error
        }
    }

    private func expose(_ stops: [Double], camera: CameraStatus,
                        progress: @Sendable (String) async -> Void) async throws {
        let code = CameraSetting.shutter.code
        guard let original = raw(code) else { throw CameraError.unsupported("Choose a shutter speed first.") }
        let seconds = CameraSetting.shutterSeconds(CameraSetting.shutter.name(for: original))
        let targets = try stops.map { stop -> UInt64 in
            guard stop != 0 else { return original }
            if let seconds, case .choices(let choices, _)? = properties[code]?.form {
                let target = seconds * pow(2, stop)
                for value in choices.compactMap(\.raw) {
                    if let duration = CameraSetting.shutterSeconds(CameraSetting.shutter.name(for: value)),
                       abs(log2(duration / target)) < 0.12 { return value }
                }
            }
            throw CameraError.unsupported("Choose a shutter speed with two stops available on either side.")
        }
        var last = original
        do {
            for (index, target) in targets.enumerated() {
                await progress("Taking \(index + 1) of \(targets.count)…")
                try Task.checkCancellation()
                try await refresh()
                guard capture != nil, status.mode == camera.mode, status[.drive]?.value == "single",
                      status[.fileFormat]?.value == camera[.fileFormat]?.value,
                      stops.count == 1 || camera.mode?.program != .m || (raw(code) == last &&
                        status[.iso]?.value == camera[.iso]?.value && status[.aperture]?.value == camera[.aperture]?.value)
                else { throw CameraError.unsupported("Camera settings changed. Check the pictures on the card.") }
                if last != target {
                    let previous = last
                    last = target
                    try await write(code, target, remember: false, expecting: previous)
                }
                try Task.checkCancellation()
                _ = try await fire(hold: .milliseconds(80), focusFirst: true)
            }
        } catch {
            try await restoreSequence(camera, original: original, last: last)
            throw error
        }
        try await restoreSequence(camera, original: original, last: last)
    }

    private func restoreSequence(_ camera: CameraStatus, original: UInt64, last: UInt64) async throws {
        guard camera.mode?.program == .m else { return }
        // Cleanup must outlive cancellation, while this sequence still holds the control lock.
        try await Task {
            do {
                try await refresh(full: true)
                let code = CameraSetting.shutter.code
                guard status.mode == camera.mode else { return }
                guard raw(code) == last else {
                    // The desk might have changed this same dial before the sequence.
                    // Closing the session must not undo a later physical adjustment.
                    if raw(code) != original { journal.forget(code, in: context) }
                    return
                }
                if original != last { try await write(code, original, remember: false, expecting: last) }
            } catch {
                throw CameraError.unsupported("Check the shutter speed on the camera. It was \(CameraSetting.shutter.name(for: original)).")
            }
        }.value
    }
}
