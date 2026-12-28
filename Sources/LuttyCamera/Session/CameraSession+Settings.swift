import Foundation

extension CameraSession {
    /// Changes a setting and confirms it by reading it back. `text` is a name from the setting's allowed values,
    /// or a plain number such as `400`, `1.8` or `-0.3`. Returns the value now set.
    @discardableResult
    public func set(_ setting: CameraSetting, to text: String) async throws -> String {
        try await exclusively { try await change(setting, to: text) }
    }

    /// `set` for a caller that already holds the control lock.
    func change(_ setting: CameraSetting, to text: String) async throws -> String {
        if setting == .log, !["on", "off"].contains(text.lowercased()) {
            throw CameraError.notAllowed(setting: setting.title, value: text, allowed: ["on", "off"])
        }
        if setting.needsMovieMode { try await enterMode(.movie) }
        guard properties[setting.code] != nil else {
            throw CameraError.unavailable(setting.title, "This camera does not report it.")
        }
        // A setting with only one possible value is read-only, and asking for that value is not an error.
        if properties[setting.code]?.availability != .unavailable, let now = raw(setting.code),
           setting.raw(from: text, among: [now]) == now { return setting.name(for: now) }
        // Allowed values depend on the mode, so wait until the setting is writable before matching the name.
        guard try await wait(timing.settle, until: { properties[setting.code]?.isWritable == true }),
              let live = properties[setting.code] else {
            throw CameraError.unavailable(setting.title, setting.hint)
        }
        let allowed: [UInt64] = if case .choices(let settable, _) = live.form { settable.compactMap(\.raw) } else { [] }
        guard let raw = setting.raw(from: text, among: allowed), live.allows(raw) else {
            throw CameraError.notAllowed(setting: setting.title, value: text, allowed: allowed.map(setting.name(for:)))
        }
        try await write(setting.code, raw)
        return setting.name(for: raw)
    }

    /// Switches between photo and movie, over the mode dial. The dial takes over again when the session closes.
    /// Without a program the current one is kept.
    public func setMode(_ kind: ShootingMode.Kind, program: ShootingMode.Program? = nil) async throws {
        try await exclusively { try await enterMode(kind, program: program) }
    }

    func enterMode(_ kind: ShootingMode.Kind, program: ShootingMode.Program? = nil) async throws {
        let now = raw(PropertyCode.programMode).flatMap(ShootingMode.init(raw:))
        if now?.kind == kind, program == nil || now?.program == program { return }
        try await enterProgram(ShootingMode(kind, program ?? now?.program ?? .m).raw)
    }

    private func enterProgram(_ program: UInt64, remember: Bool = true) async throws {
        guard raw(PropertyCode.programMode) != program else { return }
        if raw(PropertyCode.hostPriority) != 1 { try await write(PropertyCode.hostPriority, 1, remember: remember) }
        try await write(PropertyCode.programMode, program, remember: remember)
    }

    var context: SettingsJournal.Context {
        let program = raw(PropertyCode.programMode) ?? 0
        let isMovie = ShootingMode(raw: program)?.kind == .movie
        return .init(program: program, log: isMovie ? raw(PropertyCode.logMode) ?? 0 : 0)
    }

    /// Writes one property and waits until the camera reports the new value. An OK on its own proves nothing.
    func write(_ code: UInt16, _ value: UInt64, remember: Bool = true, expecting: UInt64? = nil) async throws {
        let title = Self.title(code)
        guard try await wait(timing.settle, until: { properties[code]?.isWritable == true }),
              let property = properties[code], let width = property.type.width, let original = property.current.raw else {
            throw CameraError.unavailable(title, CameraSetting.byCode[code]?.hint ?? "Its mode may not allow it.")
        }
        if let expecting, original != expecting {
            throw CameraError.unsupported("The camera changed \(title) while waiting. Its new value was left alone.")
        }
        guard original != value else { return }
        guard property.allows(value) else {
            throw CameraError.notAllowed(setting: title, value: Self.name(code, value), allowed: [])
        }
        if remember { journal.record(code, original: original, in: context) }
        try await changingPicture(code) {
            try await require(.setProperty, [UInt32(code), 1], data: Self.bytes(value, width), step: "\(title) change")
            guard try await wait(timing.settle, until: { raw(code) == value }) else {
                throw CameraError.ignored(setting: title, wanted: Self.name(code, value),
                                          actual: raw(code).map { Self.name(code, $0) } ?? "unknown")
            }
        }
    }

    private static func name(_ code: UInt16, _ value: UInt64) -> String {
        CameraSetting.byCode[code]?.name(for: value) ?? String(value)
    }

    private static func title(_ code: UInt16) -> String {
        switch code {
        case PropertyCode.programMode: "Shooting mode"
        case PropertyCode.hostPriority: "Remote control of the mode dial"
        case PropertyCode.transferSize: "Transfer size"
        case PropertyCode.lookSlotToEdit, PropertyCode.lookSlotInput: "Look slot input"
        case PropertyCode.sending: "FTP Function"
        case PropertyCode.sendsNewFiles: "Auto FTP Transfer"
        case PropertyCode.sentPhotos: "Auto FTP Target (Photo)"
        case PropertyCode.sentClips: "Auto FTP Target (Movie)"
        case PropertyCode.selectedServer: "Selected FTP server"
        default: CameraSetting.byCode[code]?.title ?? String(format: "Setting 0x%04X", Int(code))
        }
    }

    // MARK: Restore

    /// Puts settings back now, without closing. Returns those that could not be restored.
    @discardableResult
    public func restoreChanges() async throws -> [String] {
        try await exclusively {
            await restoreSettings()
            return journal.descriptions
        }
    }

    /// What could not be put back stays in the journal.
    func restoreSettings() async {
        guard !journal.isEmpty else { return }
        try? await refresh(full: true)
        var failures: [SettingsJournal.Entry] = [], failedModes: Set<UInt16> = []
        for target in journal.contexts(startingAt: context) {
            let entries = journal.entries.filter { $0.context == target }
            do {
                try await enterProgram(target.program, remember: false)
                if target.log != 0, raw(PropertyCode.logMode) != target.log {
                    try await write(PropertyCode.logMode, target.log, remember: false)
                }
            } catch {
                failures += entries
                continue
            }
            // Last changed, first restored: a later setting may only be writable because of an earlier one.
            for entry in entries.reversed() where await !putBack(entry.code, entry.original) { failures.append(entry) }
        }
        if let program = journal.movieSteps.first?.context.program {
            try? await enterProgram(program, remember: false)
            for step in journal.movieSteps.reversed() where await !putBack(step.code, step.original) { failures.append(step) }
        }
        if let log = journal.modes[PropertyCode.logMode], raw(PropertyCode.logMode) != log {
            if ShootingMode(raw: context.program)?.kind != .movie, let program = journal.logProgram {
                try? await enterProgram(program, remember: false)
            }
            if await !putBack(PropertyCode.logMode, log) { failedModes.insert(PropertyCode.logMode) }
        }
        if let program = journal.modes[PropertyCode.programMode], await !putBack(PropertyCode.programMode, program) {
            failedModes.insert(PropertyCode.programMode)
        }
        if let priority = journal.modes[PropertyCode.hostPriority] ?? (raw(PropertyCode.hostPriority) == 1 ? 0 : nil),
           await !putBack(PropertyCode.hostPriority, priority) {
            failedModes.insert(PropertyCode.hostPriority)
        }
        journal.keep(failures, modes: failedModes)
    }

    private func putBack(_ code: UInt16, _ original: UInt64) async -> Bool {
        if raw(code) == original { return true }
        return (try? await write(code, original, remember: false)) != nil
    }

    static func describe(_ code: UInt16, _ original: UInt64) -> String {
        "\(title(code)): \(name(code, original))"
    }
}
