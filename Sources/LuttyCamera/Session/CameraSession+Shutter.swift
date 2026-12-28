import Foundation

extension CameraSession {
    // MARK: Focus

    /// Half-presses the shutter, reports what focus did, and lets go.
    public func focus() async throws -> FocusResult {
        try await exclusively {
            let result = try await halfPress()
            await releaseShutter()
            return result
        }
    }

    /// Moves the focus point, given as fractions of the picture from its top left.
    ///
    /// Photo mode: the camera focuses there on the next half press or photo, so `.none` is the usual answer.
    /// Movie mode: continuous autofocus moves there by itself, also while recording. This needs a spot focus area,
    /// so a wide or zone area becomes a medium spot until `cancelTouch` or the end of the session.
    /// The live view focus box shows where the point went; the camera keeps it off the picture's edges.
    @discardableResult
    public func touch(x: Double, y: Double) async throws -> FocusResult {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            throw CameraError.unsupported("A focus point needs x and y from 0 to 1.")
        }
        return try await exclusively {
            var button = CameraControl.touch
            if ShootingMode(raw: context.program)?.kind == .movie {
                guard raw(CameraSetting.focusMode.code) != 1 else {
                    throw CameraError.unavailable("touch focus", "Turn on autofocus first.")
                }
                let area = raw(CameraSetting.focusArea.code) ?? 0
                if !Self.spotAreas.contains(area) {
                    try await write(CameraSetting.focusArea.code, Self.mediumSpot)
                    areaBeforeTouch = areaBeforeTouch ?? area
                }
                button = .focusSpot
            } else if raw(PropertyCode.touchAllowed) != 1 {
                throw CameraError.unavailable("touch focus", "It needs autofocus and Touch Function on.")
            }
            // A touch in the first moments after the shutter button is let go is answered OK and ignored.
            if let shutterReleased { try await clock.sleep(until: shutterReleased.advanced(by: timing.touchPause)) }
            focusEvent = nil
            // The camera's touch grid is 640 by 480 whatever the picture's shape.
            let point = UInt64((x * 639).rounded()) << 16 | UInt64((y * 479).rounded())
            try await require(.control, [UInt32(button.rawValue), 1], data: Self.bytes(point, 4), step: "touch focus")
            isTouching = button == .touch
            return try await focusOutcome(within: timing.touchPause)
        }
    }

    private static let mediumSpot: UInt64 = 0x102
    private static let spotAreas: Set<UInt64> = [0x101, 0x102, 0x103, 0x104]

    public func cancelTouch() async throws {
        try await exclusively {
            if isTouching {
                try await press(.cancelTouch, true)
                try await press(.cancelTouch, false)
                isTouching = false
            }
            if let area = areaBeforeTouch {
                areaBeforeTouch = nil
                if ShootingMode(raw: context.program)?.kind == .movie {
                    try await write(CameraSetting.focusArea.code, area)
                }
            }
        }
    }

    private func halfPress() async throws -> FocusResult {
        focusEvent = nil
        shutterIsDown = true
        do {
            try await press(.halfPress, true)
            if raw(CameraSetting.focusMode.code) == 1 { return .none }
            return try await focusOutcome(within: timing.focus)
        } catch {
            await releaseShutter()
            throw error
        }
    }

    private func focusOutcome(within timeout: Duration) async throws -> FocusResult {
        _ = try await wait(timeout) { [.focused, .failed].contains(focusEvent) }
        return focusEvent ?? FocusResult(raw: raw(PropertyCode.focusStatus) ?? 0)
    }

    /// Lets both shutter stages go. Runs after errors and cancellation too, so the camera never keeps shooting.
    func releaseShutter() async {
        for button in [CameraControl.release, .halfPress] {
            if (try? await press(button, false)) == nil { try? await press(button, false) }
        }
        shutterReleased = clock.now
        shutterIsDown = false
    }

    // MARK: Photos

    /// Takes a photo, or a burst while `hold` lasts if the drive mode is continuous. The pictures arrive through
    /// `startCapture`. Throws if the camera did not fire, for example because it could not focus.
    ///
    /// Without `focusFirst` the camera still refuses in autofocus until it has focused. Set manual focus to avoid that.
    @discardableResult
    public func takePhoto(hold: Duration = .milliseconds(80), focusFirst: Bool = true) async throws -> FocusResult {
        try await exclusively { try await fire(hold: hold, focusFirst: focusFirst) }
    }

    /// Caller owns the control lock across the entire sequence.
    func fire(hold: Duration, focusFirst: Bool) async throws -> FocusResult {
        guard raw(PropertyCode.recordingState) != 1 else {
            throw CameraError.shutterDidNotFire("It is recording a movie.")
        }
        if let shutterReleased { try await clock.sleep(until: shutterReleased.advanced(by: timing.shutterPause)) }
        let focus = focusFirst ? try await halfPress() : .none
        shutterFired = false
        shutterIsDown = true
        do {
            if !focusFirst { try await press(.halfPress, true) }
            try await press(.release, true)
            lastRelease = clock.now
            try await Task.sleep(for: hold)
        } catch {
            await releaseShutter()
            throw error
        }
        await releaseShutter()
        let exposure = raw(CameraSetting.shutter.code)
            .flatMap { CameraSetting.shutterSeconds(CameraSetting.shutter.name(for: $0)) } ?? 0
        let timer = raw(CameraSetting.drive.code).flatMap { CameraSetting.selfTimer(CameraSetting.drive.name(for: $0)) } ?? 0
        // Only the camera's own word for this frame counts. An image waiting or a new card entry can belong to
        // the photo before it.
        let fired = try await wait(timing.shutter + .seconds(exposure + timer)) { shutterFired }
        guard fired else {
            throw CameraError.shutterDidNotFire(focus == .failed ? "It could not focus." : "Check the camera's screen.")
        }
        return focus
    }

    // MARK: Movies

    public func startRecording() async throws {
        try await exclusively {
            guard raw(PropertyCode.recordingState) != 1 else {
                throw CameraError.recording("The camera is already recording.")
            }
            (isStartingRecording, startedRecording) = (true, true)
            defer { isStartingRecording = false }
            do {
                try await toggleRecording(to: true)
                // The state changes at the press. The first frame comes about half a second later, with this event.
                _ = try await wait(timing.movieStart) { movieResult != nil || raw(PropertyCode.recordingState) != 1 }
                guard raw(PropertyCode.recordingState) == 1, movieResult ?? 1 == 1 else {
                    throw CameraError.recording("The camera stopped recording at once. Check its screen and card.")
                }
            } catch {
                // It may run all the same. The caller may be cancelled, so another task asks the camera.
                try? await Task { try await refresh() }.value
                startedRecording = raw(PropertyCode.recordingState) == 1
                throw error
            }
        }
    }

    public func stopRecording() async throws {
        try await exclusively {
            guard raw(PropertyCode.recordingState) == 1 else {
                throw CameraError.recording("The camera is not recording.")
            }
            try await toggleRecording(to: false)
        }
    }

    /// The movie button is a toggle, so it is pressed once and the result is read, never pressed again on doubt.
    func toggleRecording(to isOn: Bool) async throws {
        movieResult = nil
        try await press(.movieButton, true)
        try? await Task.sleep(for: .milliseconds(100))
        try await press(.movieButton, false)
        let reached = try await wait(timing.movie) {
            raw(PropertyCode.recordingState) == (isOn ? 1 : 0) || (movieResult.map { $0 != 1 } ?? false)
                || raw(PropertyCode.recordingState) == 2
        }
        guard reached, raw(PropertyCode.recordingState) == (isOn ? 1 : 0) else {
            throw CameraError.recording(isOn ? "The camera did not start recording. Check its screen and card."
                : "The camera did not confirm that recording stopped. Check it before you unplug it.")
        }
    }
}
