import Foundation

extension CameraSession {
    /// The camera's 16 user look slots. Works in photo and movie mode.
    public func lookSlots() async throws -> [CameraLookSlot] {
        let reply = try await require(.displayStrings, [CameraLabelList.baseLooks], step: "its looks")
        let labels = try CameraLabelList.decode(reply.data).first { $0.kind == CameraLabelList.baseLooks }?.labels ?? []
        let slots = labels.compactMap(CameraLookSlot.init).sorted { $0.slot < $1.slot }
        guard !slots.isEmpty else { throw CameraError.unsupported("This camera has no user look slots.") }
        return slots
    }

    /// Stores a look in a slot, or in the first empty one, and sets the signal it expects. The camera is moved to
    /// movie mode for this and goes back when settings are restored. The look itself stays on the camera.
    public func sendLook(_ cube: CameraCube, to slot: LookSlot? = nil, input: LookInput = .cine,
                         replacing: Bool = false) async throws -> CameraLookSlot {
        try await exclusively {
            let slots = try await lookSlots()
            guard let target = slot.map({ slot in slots.first { $0.slot == slot } }) ?? slots.first(where: { $0.name == nil }) else {
                throw CameraError.look("All look slots are full. Choose one and allow it to be replaced.")
            }
            if let name = target.name, !replacing { throw CameraError.slotOccupied(target.slot.number, name) }
            try await enterMode(.movie)
            guard try await wait(timing.settle, until: { raw(PropertyCode.lookImportAllowed) == 1 }) else {
                throw CameraError.unavailable("look import", "Check that a card is in the camera and no menu is open.")
            }
            uploadResult = nil
            try await require(.uploadLook, [LookUpload.uploadParameter],
                              data: LookUpload(name: cube.name, file: cube.file).encoded, step: "the look")
            try await require(.installLook, [LookUpload.installParameter], data: LookUpload.install(slot: target.slot),
                              step: "the look", attempts: 20)
            guard try await wait(timing.lookInstall, until: { uploadResult != nil }), uploadResult == 1 else {
                throw CameraError.look("The camera did not store the look"
                    + (uploadResult.map { " (result \($0))." } ?? ". It sent no result."))
            }
            // The slot's label is the only proof that this file landed in this slot.
            let deadline = clock.now.advanced(by: timing.settle)
            var stored = try await lookSlots().first { $0.slot == target.slot }
            while stored?.name != cube.name, clock.now < deadline {
                try await Task.sleep(for: timing.retry)
                stored = try await lookSlots().first { $0.slot == target.slot }
            }
            guard let stored, stored.name == cube.name else {
                throw CameraError.look("Slot \(target.slot.number) shows \(stored?.name ?? "nothing") instead of \(cube.name).")
            }
            try await setLookInput(input, for: target.slot)
            return stored
        }
    }

    /// These two belong to the stored look, so they are not part of what `close()` puts back.
    private func setLookInput(_ input: LookInput, for slot: LookSlot) async throws {
        try await write(PropertyCode.lookSlotToEdit, UInt64(slot.number), remember: false)
        try await write(PropertyCode.lookSlotInput, input.raw, remember: false)
    }

    /// Chooses what the camera's screen and live view show while Log Shooting is on. The recording stays S-Log3.
    /// Lutty must not add a log look of its own on top of a live view that already carries one.
    public func monitor(_ look: MonitorLook) async throws {
        try await exclusively {
            if case .user(let slot) = look, try await lookSlots().first(where: { $0.slot == slot })?.name == nil {
                throw CameraError.look("Look slot \(slot.number) is empty.")
            }
            try await enterMode(.movie)
            guard raw(PropertyCode.logMode) == 0x501 else {
                throw CameraError.unavailable("a monitor look", "Turn on Log Shooting first.")
            }
            try await write(PropertyCode.monitorLook, look.raw)
        }
    }

    /// Removes the look in one slot. There is no way to remove them all.
    public func removeLook(_ slot: LookSlot) async throws {
        try await exclusively {
            guard try await lookSlots().first(where: { $0.slot == slot })?.name != nil else {
                throw CameraError.look("Look slot \(slot.number) is already empty.")
            }
            try await enterMode(.movie)
            if raw(PropertyCode.monitorLook) == slot.baseLookValue, properties[PropertyCode.monitorLook]?.isWritable == true {
                try await write(PropertyCode.monitorLook, MonitorLook.s709.raw, remember: false)
                journal.forget(PropertyCode.monitorLook)
            }
            guard try await wait(timing.settle, until: { properties[PropertyCode.removeLook]?.isWritable == true }) else {
                throw CameraError.unavailable("look removal", "Close menus on the camera and try again.")
            }
            try await require(.setProperty, [UInt32(PropertyCode.removeLook), 1], data: Self.bytes(UInt64(slot.number), 2),
                              step: "look removal")
            let deadline = clock.now.advanced(by: timing.settle)
            while try await lookSlots().first(where: { $0.slot == slot })?.name != nil {
                guard clock.now < deadline else {
                    throw CameraError.ignored(setting: "Look slot \(slot.number)", wanted: "empty", actual: "in use")
                }
                try await Task.sleep(for: timing.retry)
            }
        }
    }
}
