import Foundation

/// Edits to a grade that still has a creative slot (`grade.look`), which Style Layers shows as the bottom row of the
/// stack. The slot is not the same edit as a style layer: a darktable exposure at its head runs on scene light ahead
/// of the rendering (`Grade.sceneLookGain`), and a layer runs after it. So a change to the row's strength alone stays
/// a change to the slot, and only a change a layer is needed for promotes the slot to one.
public extension StyleStackEditing {
    /// The grade after the displayed stack, whose bottom row `slot` stands for the creative slot, was edited to
    /// `displayed`. Nil when nothing changed.
    ///
    /// - A change to that row's strength alone sets `grade.strength`, keeping the slot and its scene exposure.
    /// - Any other change promotes the slot to an ordinary layer with `promotedID`, in the same grade change, carrying
    ///   the row's settings. The other layers are kept as displayed.
    static func committing(_ displayed: [StyleLayerDecision], slot: StyleLayerDecision, promotedID: UUID,
                           to grade: Grade) -> Grade? {
        guard displayed != [slot] + grade.styleLayers else { return nil }
        var result = grade
        if let row = displayed.first, row.id == slot.id, Array(displayed.dropFirst()) == grade.styleLayers {
            var strengthOnly = slot
            strengthOnly.strength = row.strength
            if row == strengthOnly {
                result.strength = row.strength.isFinite ? min(1, max(0, row.strength)) : slot.strength
                return result
            }
        }
        result.look = nil
        result.styleLayers = displayed.map { layer in
            var layer = layer
            if layer.id == slot.id { layer.id = promotedID }
            return layer
        }
        return result
    }

    /// The coalescing key for a change to the creative slot's strength and nothing else in the style stack, so one
    /// drag or a run of scrolls is one Undo entry and one Automation step. Nil for any other change.
    static func slotStrengthEditKey(from before: Grade, to after: Grade) -> String? {
        guard let look = after.look, before.look?.id == look.id, before.strength != after.strength,
              before.styleLayers == after.styleLayers, before.picture == after.picture,
              before.shotMatch == after.shotMatch, before.shotGrades == after.shotGrades,
              before.technicalLook?.id == after.technicalLook?.id, before.input == after.input,
              before.rendering == after.rendering, before.autoMode == after.autoMode,
              before.autoBias == after.autoBias, before.lookLink == after.lookLink, before.retouch == after.retouch,
              before.reelCover == after.reelCover else { return nil }
        return "strength.slot." + look.id.uuidString
    }
}
