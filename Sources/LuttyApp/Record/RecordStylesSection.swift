import AppKit
@preconcurrency import CoreImage
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyComposite

// MARK: - Studio Asset Cache & Color Helpers

/// Main-thread cache for procedural built-in alpha-cutout borders and imported overlay images so live
/// SwiftUI previews and inspector swatches stay responsive and visually identical to `CompositeRenderer`.
@MainActor
enum RecordStudioAssetCache {
    private struct BuiltInBorderKey: Hashable {
        let assetID: String
        let width: Int
        let height: Int
        let tintHex: String?
    }

    private struct FileBorderKey: Hashable {
        let path: String
        let tintHex: String?
    }

    private struct TextOverlayKey: Hashable {
        let spec: CompositeOverlayTextSpec
        let width: Int
        let height: Int
        let resolvedText: String
        let baseDirectoryPath: String?
    }

    private static let ciContext = CIContext(options: [.workingColorSpace: GradeEngine.sRGB])
    private static var builtInBorders: [BuiltInBorderKey: NSImage] = [:]
    private static var fileBorders: [FileBorderKey: NSImage] = [:]
    private static var rawImages: [String: NSImage] = [:]
    private static var textOverlays: [TextOverlayKey: CGImage] = [:]

    static func textOverlayImage(
        spec: CompositeOverlayTextSpec,
        pixelSize: CGSize,
        tokenContext: TextTokenContext?,
        baseDirectory: URL? = nil
    ) -> CGImage? {
        let w = max(2, min(4096, Int(pixelSize.width.rounded())))
        let h = max(2, min(4096, Int(pixelSize.height.rounded())))
        let resolvedText = TextTokens.resolve(spec.text, in: tokenContext).text
        let key = TextOverlayKey(
            spec: spec,
            width: w,
            height: h,
            resolvedText: resolvedText,
            baseDirectoryPath: baseDirectory?.path
        )
        if let cached = textOverlays[key] {
            return cached
        }
        guard let cgImage = CompositeRenderer.renderTextOverlayImage(
            spec: spec,
            in: CGSize(width: w, height: h),
            tokenContext: tokenContext,
            baseDirectory: baseDirectory
        ) else {
            return nil
        }
        if textOverlays.count > 64 { textOverlays.removeAll(keepingCapacity: true) }
        textOverlays[key] = cgImage
        return cgImage
    }

    static func visualBorderImage(
        for spec: VisualBorderSpec,
        pixelSize: CGSize,
        baseDirectory: URL? = nil
    ) -> NSImage? {
        guard !spec.isEmpty else { return nil }
        let w = max(32, min(1024, Int(pixelSize.width.rounded())))
        let h = max(32, min(1024, Int(pixelSize.height.rounded())))
        let normalizedTint = spec.tintHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tint = (normalizedTint?.isEmpty == false) ? normalizedTint : nil

        if let rawPath = spec.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty {
            let url = RecordLayoutAssetStore.resolveAssetURL(rawPath, relativeTo: baseDirectory)
            let key = FileBorderKey(path: url.path, tintHex: tint)
            if let cached = fileBorders[key] {
                return cached
            }
            guard let ciImage = CompositeRenderer.resolveVisualBorderImage(
                spec,
                targetSize: CGSize(width: w, height: h),
                baseDirectory: baseDirectory
            ),
            let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB) else {
                return nil
            }
            let image = NSImage(cgImage: cgImage, size: ciImage.extent.size)
            if fileBorders.count > 48 { fileBorders.removeAll(keepingCapacity: true) }
            fileBorders[key] = image
            return image
        }

        if let assetID = spec.assetID?.trimmingCharacters(in: .whitespacesAndNewlines), !assetID.isEmpty {
            // Quantize to 64 px buckets so live resize drags reuse cached renders cleanly.
            let bucketW = max(64, ((w + 63) / 64) * 64)
            let bucketH = max(64, ((h + 63) / 64) * 64)
            let key = BuiltInBorderKey(assetID: assetID, width: bucketW, height: bucketH, tintHex: tint)
            if let cached = builtInBorders[key] {
                return cached
            }
            guard let ciImage = RecordBuiltInBorders.borderImage(
                assetID: assetID,
                in: CGSize(width: bucketW, height: bucketH),
                tintHex: tint
            ),
            let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB) else {
                return nil
            }
            let image = NSImage(cgImage: cgImage, size: CGSize(width: bucketW, height: bucketH))
            if builtInBorders.count > 64 { builtInBorders.removeAll(keepingCapacity: true) }
            builtInBorders[key] = image
            return image
        }

        return nil
    }

    static func overlayImage(path: String, baseDirectory: URL? = nil) -> NSImage? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url = RecordLayoutAssetStore.resolveAssetURL(trimmed, relativeTo: baseDirectory)
        if let cached = rawImages[url.path] {
            return cached
        }
        guard FileManager.default.fileExists(atPath: url.path),
              let loaded = NSImage(contentsOf: url) else {
            return nil
        }
        if rawImages.count > 48 { rawImages.removeAll(keepingCapacity: true) }
        rawImages[url.path] = loaded
        return loaded
    }

    static func color(fromHex raw: String, fallback: Color = .white) -> Color {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard let value = UInt64(cleaned, radix: 16) else { return fallback }
        switch cleaned.count {
        case 3:
            let r = Double((value >> 8) & 0xF) / 15.0
            let g = Double((value >> 4) & 0xF) / 15.0
            let b = Double(value & 0xF) / 15.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
        default:
            return fallback
        }
    }
}

// MARK: - Shared Layout Studio Adapter

/// Unified value adapter connecting `RecordLayoutEditorCanvas`, `RecordLayoutPartsContent`, and
/// `RecordStylesContent` to either Capture (`RecordWorkspace`) or Composite (`CompositeWorkspace`).
@MainActor
struct RecordLayoutStudioAdapter {
    let layout: CompositeLayout
    let logicalCanvasSize: CGSize
    let selectedPartID: String?
    let baseDirectory: URL?
    let userStyles: [RecordPartStyle]
    let userLayouts: [CompositeLayout]
    let copiedStyle: RecordPartStyle?
    let isEditable: Bool
    let canUndo: Bool
    let canRedo: Bool
    let undoTitle: String?
    let redoTitle: String?
    let snapEnabled: Bool
    let showSafeMargins: Bool
    let assignableSources: [(id: String, label: String)]

    let onSelectPart: (String?) -> Void
    let onPreviewLayout: (CompositeLayout) -> Void
    let onCommitLayout: (CompositeLayout, String) -> Void
    let onCommitPreviewedLayout: (String) -> Void
    let onApplyStyle: (RecordPartStyle, String) -> Void
    let onCopyStyle: (String) -> Void
    let onPasteStyle: (String) -> Void
    let onSaveStyle: (String, String) -> Void
    let onRenameStyle: (String, String) -> Void
    let onDeleteStyle: (String) -> Void
    let onSaveNamedLayout: (String) -> Void
    let onSelectNamedLayout: (CompositeLayout) -> Void
    let onDeleteNamedLayout: (String) -> Void
    let onApplyLayoutToAllScenes: (() -> Void)?
    let onAddTextPart: () -> Void
    let onAddImagePart: @MainActor @Sendable (URL, CGPoint?) -> Void
    let onImportVisualBorder: (URL, String) -> Void
    let onImportFont: (URL, String) -> Void
    let onResetPart: (String) -> Void
    let onResetLayout: () -> Void
    let onSwitchPresetLayout: (String) -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onSetSnapEnabled: (Bool) -> Void
    let onSetShowSafeMargins: (Bool) -> Void
    let onAssignSource: ((CompositeSlotRole, String?) -> Void)?
    let onSetFocusRegion: ((CompositeRect?) -> Void)?
    let sourceSizeForPart: (String) -> CGSize?
    var onDropMediaOnSlot: (@MainActor @Sendable ([URL], CompositeSlot?, CGPoint) -> Void)? = nil
    var onRevealLayoutSection: (() -> Void)? = nil
    var onExitStudio: (() -> Void)? = nil
    var onEnterFocusRegionMode: (() -> Void)? = nil
    var onFixSourceInEditor: ((CompositeSlotRole, Page) -> Void)? = nil

    var aspectClass: CompositeAspectClass {
        CompositeAspectClass.classify(
            width: Double(logicalCanvasSize.width),
            height: Double(logicalCanvasSize.height)
        )
    }

    /// Back-to-front unified draw order across slots and custom overlay parts.
    var unifiedLayerIDs: [String] {
        layout.unifiedLayerOrder(aspectClass: aspectClass)
    }

    /// Active selected part ID, or the first visible foreground layer as a convenient default for inspector controls.
    var effectiveInspectorTargetID: String? {
        if let selectedPartID,
           layout.slot(id: selectedPartID, aspectClass: aspectClass) != nil
           || layout.customPart(id: selectedPartID) != nil {
            return selectedPartID
        }
        let ordered = unifiedLayerIDs.reversed()
        if let preferred = ordered.first(where: { id in
            if let slot = layout.slot(id: id, aspectClass: aspectClass) {
                return slot.role != .background && !slot.isHidden
            }
            return !(layout.customPart(id: id)?.isHidden ?? true)
        }) {
            return preferred
        }
        return unifiedLayerIDs.last
    }

    func partName(for id: String) -> String {
        if let part = layout.customPart(id: id) {
            return part.name
        }
        if let slot = layout.slot(id: id, aspectClass: aspectClass) {
            switch slot.role {
            case .background: return "Background"
            case .focus: return "Screen"
            case .secondary: return "Content"
            case .camera: return "Camera"
            case .card: return "Title Card"
            }
        }
        return id
    }

    func partSymbol(for id: String) -> String {
        if let part = layout.customPart(id: id) {
            return part.isText ? "textformat" : "photo"
        }
        if let slot = layout.slot(id: id, aspectClass: aspectClass) {
            switch slot.role {
            case .background: return "photo.fill"
            case .focus: return "display"
            case .secondary: return "rectangle.stack"
            case .camera: return "video"
            case .card: return "text.rectangle"
            }
        }
        return "square"
    }

    func isCustomPart(_ id: String) -> Bool {
        layout.customPart(id: id) != nil
    }

    func isLocked(_ id: String) -> Bool {
        if let slot = layout.slot(id: id, aspectClass: aspectClass) { return slot.isLocked }
        if let part = layout.customPart(id: id) { return part.isLocked }
        return false
    }

    func isHidden(_ id: String) -> Bool {
        if let slot = layout.slot(id: id, aspectClass: aspectClass) { return slot.isHidden }
        if let part = layout.customPart(id: id) { return part.isHidden }
        return false
    }

    func frame(of id: String) -> CompositeRect? {
        layout.slot(id: id, aspectClass: aspectClass)?.frame ?? layout.customPart(id: id)?.frame
    }

    func shape(of id: String) -> CompositeSlotShape? {
        layout.slot(id: id, aspectClass: aspectClass)?.shape ?? layout.customPart(id: id)?.shape
    }

    func opacity(of id: String) -> Double {
        if let slot = layout.slot(id: id, aspectClass: aspectClass) { return slot.effectiveOpacity }
        if let part = layout.customPart(id: id) { return part.opacity }
        return 1.0
    }

    func fit(of id: String) -> CompositeSlotFit {
        if let slot = layout.slot(id: id, aspectClass: aspectClass) { return slot.fit }
        if let part = layout.customPart(id: id) { return part.fit }
        return .fill
    }

    func isMirrored(_ id: String) -> Bool {
        if let slot = layout.slot(id: id, aspectClass: aspectClass) { return slot.isMirrored }
        if let part = layout.customPart(id: id) { return part.isMirrored }
        return false
    }

    func border(of id: String) -> CompositeSlotBorder? {
        layout.slot(id: id, aspectClass: aspectClass)?.border ?? layout.customPart(id: id)?.border
    }

    func shadow(of id: String) -> CompositeSlotShadow? {
        if let slot = layout.slot(id: id, aspectClass: aspectClass) {
            if let explicit = slot.shadow { return explicit }
            if slot.hasShadow {
                return CompositeSlotShadow(opacity: 0.35, blurFraction: 0.015, offsetYFraction: 0.008)
            }
            return nil
        }
        return layout.customPart(id: id)?.shadow
    }

    func visualBorder(of id: String) -> VisualBorderSpec? {
        layout.slot(id: id, aspectClass: aspectClass)?.visualBorder ?? layout.customPart(id: id)?.visualBorder
    }

    func backdropStyle(of id: String) -> CompositeBackdropStyle {
        if let slot = layout.slot(id: id, aspectClass: aspectClass) { return slot.backdropStyle ?? .none }
        if let part = layout.customPart(id: id) { return part.backdropStyle }
        return .none
    }

    func styleID(of id: String) -> String? {
        layout.slot(id: id, aspectClass: aspectClass)?.styleID ?? layout.customPart(id: id)?.styleID
    }

    // MARK: - Studio Mutations

    func updatePart(
        _ id: String,
        label: String,
        commit: Bool = true,
        slotTransform: (inout CompositeSlot) -> Void,
        partTransform: (inout CompositeOverlayPart) -> Void
    ) {
        guard isEditable else { return }
        let updated: CompositeLayout
        if layout.slot(id: id, aspectClass: aspectClass) != nil {
            updated = layout.updatingSlot(id: id, aspectClass: aspectClass, slotTransform)
        } else if layout.customPart(id: id) != nil {
            updated = layout.updatingCustomPart(id: id, partTransform)
        } else {
            return
        }
        guard updated != layout else { return }
        if commit {
            onCommitLayout(updated, label)
        } else {
            onPreviewLayout(updated)
        }
    }

    func bringToFront(_ id: String) {
        guard isEditable else { return }
        let updated = layout.bringingToFront(id: id, aspectClass: aspectClass)
        if updated != layout { onCommitLayout(updated, "Bring Part to Front · \(partName(for: id))") }
    }

    func bringForward(_ id: String) {
        guard isEditable else { return }
        let updated = layout.bringingForward(id: id, aspectClass: aspectClass)
        if updated != layout { onCommitLayout(updated, "Bring Part Forward · \(partName(for: id))") }
    }

    func sendBackward(_ id: String) {
        guard isEditable else { return }
        let updated = layout.sendingBackward(id: id, aspectClass: aspectClass)
        if updated != layout { onCommitLayout(updated, "Send Part Backward · \(partName(for: id))") }
    }

    func sendToBack(_ id: String) {
        guard isEditable else { return }
        let updated = layout.sendingToBack(id: id, aspectClass: aspectClass)
        if updated != layout { onCommitLayout(updated, "Send Part to Back · \(partName(for: id))") }
    }

    func applyQuickResize(_ preset: CompositeQuickResizePreset, to id: String) {
        guard isEditable, !isLocked(id), let current = frame(of: id) else { return }
        let resized = CompositeLayoutGeometry.rect(
            for: preset,
            currentFrame: current,
            canvasSize: logicalCanvasSize
        )
        updatePart(
            id,
            label: "Resize Part · \(partName(for: id))",
            slotTransform: { $0.frame = resized },
            partTransform: { $0.frame = resized }
        )
    }

    func setShape(_ newShape: CompositeSlotShape, for id: String, commit: Bool = true) {
        updatePart(
            id,
            label: "Change Shape · \(partName(for: id))",
            commit: commit,
            slotTransform: { $0.shape = newShape; $0.styleID = nil },
            partTransform: { $0.shape = newShape; $0.styleID = nil }
        )
    }

    func setMatchSourceCircle(for id: String) {
        guard isEditable, !isLocked(id), let current = frame(of: id) else { return }
        let squared = CompositeLayoutGeometry.rect(
            for: .matchSourceAspect(sourceSize: CGSize(width: 1, height: 1)),
            currentFrame: current,
            canvasSize: logicalCanvasSize
        )
        updatePart(
            id,
            label: "Change Shape · \(partName(for: id))",
            slotTransform: { $0.shape = .circle; $0.frame = squared; $0.styleID = nil },
            partTransform: { $0.shape = .circle; $0.frame = squared; $0.styleID = nil }
        )
    }

    func setFit(_ newFit: CompositeSlotFit, for id: String) {
        updatePart(
            id,
            label: "Change Framing · \(partName(for: id))",
            slotTransform: { $0.fit = newFit },
            partTransform: { $0.fit = newFit }
        )
    }

    func toggleMirror(_ id: String) {
        updatePart(
            id,
            label: "Flip Part · \(partName(for: id))",
            slotTransform: { $0.isMirrored.toggle() },
            partTransform: { $0.isMirrored.toggle() }
        )
    }

    func setOpacity(_ value: Double, for id: String, commit: Bool = true) {
        let clamped = min(1.0, max(0.0, value))
        updatePart(
            id,
            label: "Adjust Opacity · \(partName(for: id))",
            commit: commit,
            slotTransform: { $0.opacity = clamped; $0.styleID = nil },
            partTransform: { $0.opacity = clamped; $0.styleID = nil }
        )
    }

    func setBackdrop(_ style: CompositeBackdropStyle, for id: String) {
        updatePart(
            id,
            label: "Change Backdrop · \(partName(for: id))",
            slotTransform: { $0.backdropStyle = style; $0.styleID = nil },
            partTransform: { $0.backdropStyle = style; $0.styleID = nil }
        )
    }

    func setSolidBorder(_ newBorder: CompositeSlotBorder?, for id: String, commit: Bool = true) {
        updatePart(
            id,
            label: newBorder == nil ? "Clear Border · \(partName(for: id))" : "Edit Border · \(partName(for: id))",
            commit: commit,
            slotTransform: { $0.border = newBorder; $0.styleID = nil },
            partTransform: { $0.border = newBorder; $0.styleID = nil }
        )
    }

    func setShadow(_ newShadow: CompositeSlotShadow?, for id: String, commit: Bool = true) {
        updatePart(
            id,
            label: newShadow == nil ? "Clear Shadow · \(partName(for: id))" : "Edit Shadow · \(partName(for: id))",
            commit: commit,
            slotTransform: {
                $0.shadow = newShadow
                $0.hasShadow = newShadow != nil
                $0.styleID = nil
            },
            partTransform: {
                $0.shadow = newShadow
                $0.styleID = nil
            }
        )
    }

    func setVisualBorder(_ spec: VisualBorderSpec?, for id: String, commit: Bool = true) {
        updatePart(
            id,
            label: spec == nil ? "Clear Frame · \(partName(for: id))" : "Edit Frame · \(partName(for: id))",
            commit: commit,
            slotTransform: { $0.visualBorder = spec; $0.styleID = nil },
            partTransform: { $0.visualBorder = spec; $0.styleID = nil }
        )
    }

    func toggleLock(_ id: String) {
        updatePart(
            id,
            label: isLocked(id) ? "Unlock Part · \(partName(for: id))" : "Lock Part · \(partName(for: id))",
            slotTransform: { $0.isLocked.toggle() },
            partTransform: { $0.isLocked.toggle() }
        )
    }

    func toggleHidden(_ id: String) {
        updatePart(
            id,
            label: isHidden(id) ? "Show Part · \(partName(for: id))" : "Hide Part · \(partName(for: id))",
            slotTransform: { $0.isHidden.toggle() },
            partTransform: { $0.isHidden.toggle() }
        )
    }

    func duplicateCustomPart(_ id: String) {
        guard isEditable, isCustomPart(id) else { return }
        let beforeIDs = Set((layout.customParts ?? []).map(\.id))
        let updated = layout.duplicatingCustomPart(id: id)
        guard updated != layout else { return }
        onCommitLayout(updated, "Duplicate Part · \(partName(for: id))")
        if let created = (updated.customParts ?? []).first(where: { !beforeIDs.contains($0.id) }) {
            onSelectPart(created.id)
        }
    }

    func deleteCustomPart(_ id: String) {
        guard isEditable, isCustomPart(id), !isLocked(id) else { return }
        let name = partName(for: id)
        let updated = layout.removingCustomPart(id: id)
        guard updated != layout else { return }
        onCommitLayout(updated, "Delete Part · \(name)")
        if selectedPartID == id {
            onSelectPart(nil)
        }
    }

    func cycleSelection(forward: Bool) {
        let visibleIDs = unifiedLayerIDs.filter { !isHidden($0) }
        guard !visibleIDs.isEmpty else {
            onSelectPart(nil)
            return
        }
        guard let current = selectedPartID, let idx = visibleIDs.firstIndex(of: current) else {
            onSelectPart(forward ? visibleIDs.last : visibleIDs.first)
            return
        }
        let nextIndex = forward
            ? (idx + 1) % visibleIDs.count
            : (idx - 1 + visibleIDs.count) % visibleIDs.count
        onSelectPart(visibleIDs[nextIndex])
    }

    func nudgeSelected(dx: Double, dy: Double) {
        guard isEditable, let id = selectedPartID, !isLocked(id), !isHidden(id),
              let current = frame(of: id) else { return }
        let nudged = CompositeLayoutGeometry.clamped(CompositeRect(
            x: current.x + dx,
            y: current.y + dy,
            width: current.width,
            height: current.height
        ))
        updatePart(
            id,
            label: "Move Part · \(partName(for: id))",
            slotTransform: { $0.frame = nudged },
            partTransform: { $0.frame = nudged }
        )
    }

    func updateTextSpec(
        for id: String,
        label: String = "Edit Text Overlay",
        commit: Bool = true,
        _ mutate: (inout CompositeOverlayTextSpec) -> Void
    ) {
        guard isEditable else { return }
        let updated = layout.updatingCustomPart(id: id) { part in
            guard case var .text(spec) = part.content else { return }
            mutate(&spec)
            part.content = .text(spec)
        }
        guard updated != layout else { return }
        if commit {
            onCommitLayout(updated, label)
        } else {
            onPreviewLayout(updated)
        }
    }

    func updatePartName(for id: String, name: String, commit: Bool = true) {
        guard isEditable, isCustomPart(id) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let updated = layout.updatingCustomPart(id: id) { part in
            part.name = trimmed
        }
        guard updated != layout else { return }
        if commit {
            onCommitLayout(updated, "Rename Layer")
        } else {
            onPreviewLayout(updated)
        }
    }

    func replaceImagePart(for id: String, from url: URL) {
        guard isEditable, isCustomPart(id) else { return }
        guard let imported = try? RecordLayoutAssetStore.importBorderImage(from: url) else { return }
        let updated = layout.updatingCustomPart(id: id) { part in
            let currentFit = part.fit
            part.content = .image(path: imported, fit: currentFit)
        }
        if updated != layout {
            onCommitLayout(updated, "Replace Overlay Image")
        }
    }

    func presentAddImagePanel() {
        let panel = NSOpenPanel()
        panel.message = "Choose an image overlay (PNG, WebP, HEIC, JPEG, or SVG)"
        panel.allowedContentTypes = [.image, .png, .svg, .pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onAddImagePart(url, nil)
    }

    func presentVisualBorderPanel(for id: String) {
        let panel = NSOpenPanel()
        panel.message = "Choose a transparent alpha-cutout visual border image (PNG, WebP, HEIC, or SVG)"
        panel.allowedContentTypes = [.png, .image, .svg, .pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onImportVisualBorder(url, id)
    }

    func presentFontPanel(for id: String) {
        let panel = NSOpenPanel()
        panel.message = "Import a custom font (.ttf, .otf, .ttc, or .otc)"
        let fontTypes = ["ttf", "otf", "ttc", "otc"].compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = fontTypes.isEmpty ? [.font] : fontTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onImportFont(url, id)
    }
}

// MARK: - Shadow & Shape Presets

enum RecordStudioShadowPreset: String, CaseIterable, Identifiable {
    case off = "Off"
    case subtle = "Subtle"
    case medium = "Medium"
    case deep = "Deep"

    var id: Self { self }

    var spec: CompositeSlotShadow? {
        switch self {
        case .off: nil
        case .subtle: CompositeSlotShadow(opacity: 0.25, blurFraction: 0.012, offsetYFraction: 0.006)
        case .medium: CompositeSlotShadow(opacity: 0.38, blurFraction: 0.020, offsetYFraction: 0.010)
        case .deep: CompositeSlotShadow(opacity: 0.56, blurFraction: 0.032, offsetYFraction: 0.016)
        }
    }

    static func matching(_ shadow: CompositeSlotShadow?) -> Self {
        guard let shadow, shadow.opacity > 0.01 else { return .off }
        if shadow.opacity < 0.31 { return .subtle }
        if shadow.opacity < 0.48 { return .medium }
        return .deep
    }
}

enum RecordStudioShapeKind: String, CaseIterable, Identifiable {
    case rectangle = "Rectangle"
    case rounded = "Rounded"
    case circle = "Circle"
    case squircle = "Squircle"
    case ellipse = "Ellipse"
    case pill = "Pill"

    var id: Self { self }

    static func from(_ shape: CompositeSlotShape) -> Self {
        switch shape {
        case .rectangle: .rectangle
        case .rounded: .rounded
        case .circle: .circle
        case .squircle: .squircle
        case .ellipse: .ellipse
        case .pill: .pill
        }
    }

    func makeShape(cornerFraction: Double = 0.08) -> CompositeSlotShape {
        switch self {
        case .rectangle: .rectangle
        case .rounded: .rounded(cornerFraction: cornerFraction)
        case .circle: .circle
        case .squircle: .squircle(cornerFraction: cornerFraction)
        case .ellipse: .ellipse
        case .pill: .pill
        }
    }
}

// MARK: - Shared Inline Name Prompt (A4-32)

private struct RecordInlineNamePrompt: View {
    let placeholder: String
    let saveTitle: String
    @Binding var text: String
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    init(
        placeholder: String,
        saveTitle: String = "Save",
        text: Binding<String>,
        onCommit: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.placeholder = placeholder
        self.saveTitle = saveTitle
        _text = text
        self.onCommit = onCommit
        self.onCancel = onCancel
    }

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .onSubmit {
                    if !trimmed.isEmpty { onCommit(trimmed) }
                }
            Button(saveTitle) {
                if !trimmed.isEmpty { onCommit(trimmed) }
            }
            .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
            .disabled(trimmed.isEmpty)
            Button("Cancel", action: onCancel)
                .buttonStyle(LuttyButtonStyle(compact: true))
        }
    }
}

// MARK: - Layout Parts Inspector Section ("record.layoutParts")

struct RecordLayoutPartsContent: View {
    let studio: RecordLayoutStudioAdapter

    private enum TextEditField: Hashable {
        case layerName(String)
        case textContent(String)
        case textColor(String)
    }

    @MainActor
    private final class PartsUIState: ObservableObject {
        @Published var cachedSystemFonts: [String] = []
        @Published var showingSaveLayoutPrompt = false
        @Published var newLayoutName = ""

        func ensureFontsLoaded() {
            if cachedSystemFonts.isEmpty {
                let fonts = RecordLayoutAssetStore.systemFontNames()
                cachedSystemFonts = fonts.isEmpty ? ["Helvetica Neue", "SF Pro", "Avenir Next", "Menlo"] : fonts
            }
        }
    }

    @StateObject private var ui = PartsUIState()
    @FocusState private var focusedField: TextEditField?

    var body: some View {
        let orderedFrontToBack = Array(studio.unifiedLayerIDs.reversed())
        let activeID = studio.effectiveInspectorTargetID

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Save Layout As…",
                    systemImage: "square.and.arrow.down",
                    detail: "Save this customised layout as a reusable named layout.",
                    showsTitle: true
                ) {
                    ui.newLayoutName = "\(studio.layout.name) Custom"
                    ui.showingSaveLayoutPrompt.toggle()
                }
                if let applyAll = studio.onApplyLayoutToAllScenes {
                    LuttyIconButton(
                        title: "Apply to All Scenes",
                        systemImage: "rectangle.stack",
                        detail: "Apply this layout across every scene in the Composite project.",
                        showsTitle: true,
                        action: applyAll
                    )
                }
            }
            .disabled(!studio.isEditable)

            if ui.showingSaveLayoutPrompt {
                RecordInlineNamePrompt(
                    placeholder: "Layout name",
                    text: $ui.newLayoutName,
                    onCommit: { name in
                        studio.onSaveNamedLayout(name)
                        ui.showingSaveLayoutPrompt = false
                    },
                    onCancel: { ui.showingSaveLayoutPrompt = false }
                )
            }

            LuttyDisclosure(
                "Layers",
                id: "record.layoutParts.layers",
                detail: "\(orderedFrontToBack.count)",
                level: .group
            ) {
                ForEach(orderedFrontToBack, id: \.self) { id in
                    layerRow(id, isSelected: studio.selectedPartID == id)
                }
            }

            if let targetID = activeID {
                LuttyDisclosure(
                    "Selected Part",
                    id: "record.layoutParts.selected",
                    detail: studio.partName(for: targetID),
                    level: .group
                ) {
                    selectedLayerDetails(for: targetID)
                }

                if let part = studio.layout.customPart(id: targetID),
                   case let .text(spec) = part.content {
                    LuttyDisclosure(
                        "Text",
                        id: "record.layoutParts.text",
                        detail: spec.fontName,
                        level: .group
                    ) {
                        textPartEditor(id: targetID, spec: spec)
                    }
                }
            }
        }
        .onAppear { ui.ensureFontsLoaded() }
        .onChange(of: focusedField) { previous, _ in
            guard let previous else { return }
            switch previous {
            case .layerName:
                studio.onCommitPreviewedLayout("Rename Part")
            case .textContent:
                studio.onCommitPreviewedLayout("Edit Text")
            case .textColor:
                studio.onCommitPreviewedLayout("Change Text Colour")
            }
        }
    }

    private func layerRow(_ id: String, isSelected: Bool) -> some View {
        let hidden = studio.isHidden(id)
        let locked = studio.isLocked(id)
        let isCustom = studio.isCustomPart(id)

        return LuttyListRow(isSelected: isSelected, horizontalPadding: 8, verticalPadding: 5) {
            HStack(spacing: 6) {
                Button {
                    studio.onSelectPart(id)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: studio.partSymbol(for: id))
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                            .frame(width: 14)

                        Text(studio.partName(for: id))
                            .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(hidden ? LuttyTheme.secondary : LuttyTheme.primary)
                            .strikethrough(hidden)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    studio.toggleLock(id)
                } label: {
                    Image(systemName: locked ? "lock.fill" : "lock.open")
                        .font(LuttyTheme.captionFont)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(locked ? LuttyTheme.accent : LuttyTheme.secondary)
                .optionTooltip(
                    locked ? "Unlock Position" : "Lock Position",
                    detail: locked ? "Allow dragging and resizing this part on the stage." : "Prevent accidental dragging or resizing of this part."
                )
                .accessibilityLabel(locked ? "Unlock \(studio.partName(for: id))" : "Lock \(studio.partName(for: id))")
                .disabled(!studio.isEditable)

                Button {
                    studio.toggleHidden(id)
                } label: {
                    Image(systemName: hidden ? "eye.slash" : "eye")
                        .font(LuttyTheme.captionFont)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(hidden ? LuttyTheme.warning : LuttyTheme.secondary)
                .optionTooltip(
                    hidden ? "Show Part" : "Hide Part",
                    detail: hidden ? "Show this part in the layout." : "Hide this part without deleting it."
                )
                .accessibilityLabel(hidden ? "Show \(studio.partName(for: id))" : "Hide \(studio.partName(for: id))")
                .disabled(!studio.isEditable)

                if isCustom {
                    Button {
                        studio.duplicateCustomPart(id)
                    } label: {
                        Image(systemName: "plus.square.on.square")
                            .font(LuttyTheme.captionFont)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Duplicate Part", detail: "Create a copy of this custom layout part.")
                    .accessibilityLabel("Duplicate \(studio.partName(for: id))")
                    .disabled(!studio.isEditable)

                    Button {
                        studio.deleteCustomPart(id)
                    } label: {
                        Image(systemName: "trash")
                            .font(LuttyTheme.captionFont)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(locked ? LuttyTheme.secondary.opacity(LuttyTheme.disabledOpacity) : LuttyTheme.error)
                    .accessibilityLabel("Delete \(studio.partName(for: id))")
                    .optionTooltip("Delete Custom Part", detail: "Remove this custom part from the layout.")
                    .disabled(!studio.isEditable || locked)
                }
            }
        }
    }

    @ViewBuilder
    private func selectedLayerDetails(for id: String) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 4) {
                orderButton("Front", systemImage: "square.2.layers.3d.top.filled") { studio.bringToFront(id) }
                orderButton("Up", systemImage: "arrow.up") { studio.bringForward(id) }
                orderButton("Down", systemImage: "arrow.down") { studio.sendBackward(id) }
                orderButton("Back", systemImage: "square.2.layers.3d.bottom.filled") { studio.sendToBack(id) }
            }
            .disabled(!studio.isEditable)

            if !studio.isCustomPart(id) {
                HStack {
                    Spacer(minLength: 0)
                    Button("Reset Part") {
                        studio.onResetPart(id)
                    }
                    .font(LuttyTheme.captionFont)
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .disabled(!studio.isEditable)
                }
            }

            if let part = studio.layout.customPart(id: id) {
                LuttyFormRow("Name", field: true) {
                    TextField("Layer name", text: Binding(
                        get: { part.name },
                        set: { studio.updatePartName(for: id, name: $0, commit: false) }
                    ))
                    .focused($focusedField, equals: .layerName(id))
                    .onSubmit { studio.onCommitPreviewedLayout("Rename Layer") }
                }
                .disabled(!studio.isEditable)

                if case let .image(path, _) = part.content {
                    imagePartEditor(id: id, path: path)
                }
            } else {
                LuttyPicker("Framing", selection: Binding(
                    get: { studio.fit(of: id) },
                    set: { studio.setFit($0, for: id) }
                ), choices: [
                    LuttyChoice(.fill, "Fill Slot (Crop)"),
                    LuttyChoice(.fit, "Fit Whole Source"),
                ])
                .disabled(!studio.isEditable)

                Toggle("Flip horizontal (mirror)", isOn: Binding(
                    get: { studio.isMirrored(id) },
                    set: { _ in studio.toggleMirror(id) }
                ))
                .disabled(!studio.isEditable)
            }
        }
    }

    private func orderButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(LuttyTheme.captionFont.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(LuttyButtonStyle(compact: true))
    }

    @ViewBuilder
    private func imagePartEditor(id: String, path: String) -> some View {
        LuttyFormRow("Image", field: true) {
            Button(URL(fileURLWithPath: path).lastPathComponent) {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.image, .png, .svg, .pdf]
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url {
                    studio.replaceImagePart(for: id, from: url)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .disabled(!studio.isEditable)

        LuttyPicker("Framing", selection: Binding(
            get: { studio.fit(of: id) },
            set: { studio.setFit($0, for: id) }
        ), choices: [
            LuttyChoice(.fit, "Fit Whole Image"),
            LuttyChoice(.fill, "Fill Frame (Crop)"),
        ])
        .disabled(!studio.isEditable)

        Toggle("Flip horizontal (mirror)", isOn: Binding(
            get: { studio.isMirrored(id) },
            set: { _ in studio.toggleMirror(id) }
        ))
        .disabled(!studio.isEditable)
    }

    @ViewBuilder
    private func textPartEditor(id: String, spec: CompositeOverlayTextSpec) -> some View {
        LuttyFormRow("Text", field: true) {
            TextField("Label or token…", text: Binding(
                get: { spec.text },
                set: { value in studio.updateTextSpec(for: id, label: "Edit Text", commit: false) { $0.text = value } }
            ))
            .focused($focusedField, equals: .textContent(id))
            .onSubmit { studio.onCommitPreviewedLayout("Edit Text") }
        }
        .disabled(!studio.isEditable)

        LuttyFlowLayout(spacing: 4, rowSpacing: 4) {
            ForEach(["{date}", "{name}", "{camera}", "{title}"], id: \.self) { token in
                Button(token) {
                    studio.updateTextSpec(for: id, label: "Insert Token") {
                        $0.text = $0.text.isEmpty ? token : "\($0.text) \(token)"
                    }
                }
                .font(LuttyTheme.captionFont.monospaced())
                .buttonStyle(LuttyButtonStyle(compact: true))
            }
        }
        .disabled(!studio.isEditable)

        let fontChoices: [LuttyChoice<String>] = {
            var names = ui.cachedSystemFonts
            if !names.contains(spec.fontName) {
                names.insert(spec.fontName, at: 0)
            }
            return names.prefix(120).map { LuttyChoice($0, $0) }
        }()

        HStack(spacing: 6) {
            LuttyPicker("Font", selection: Binding(
                get: { spec.fontName },
                set: { name in studio.updateTextSpec(for: id, label: "Change Font") { $0.fontName = name } }
            ), choices: fontChoices)
            LuttyIconButton(title: "Import Font…", systemImage: "plus", detail: "Import a .ttf or .otf font file.") {
                studio.presentFontPanel(for: id)
            }
        }
        .disabled(!studio.isEditable)

        LuttySlider(
            title: "Text size",
            value: Binding(
                get: { spec.fontScale },
                set: { val in studio.updateTextSpec(for: id, label: "Adjust Text Size", commit: false) { $0.fontScale = val } }
            ),
            range: 0.08...0.65,
            step: 0.01,
            readout: "\(Int((spec.fontScale * 100).rounded()))%",
            resetTo: 0.24,
            onEditingChanged: { editing in
                if !editing {
                    studio.onCommitPreviewedLayout("Adjust Text Size")
                }
            }
        )
        .disabled(!studio.isEditable)

        LuttyPicker("Align", selection: Binding(
            get: { spec.alignment },
            set: { align in studio.updateTextSpec(for: id, label: "Change Text Alignment") { $0.alignment = align } }
        ), choices: [
            LuttyChoice(.left, "Left"),
            LuttyChoice(.center, "Centre"),
            LuttyChoice(.right, "Right"),
        ])
        .disabled(!studio.isEditable)

        LuttyFormRow("Text colour", field: true) {
            LuttyColorSwatchRow(
                presets: ["#FFFFFF", "#111318", "#38BDF8", "#FACC15", "#F43F5E"],
                selectedHex: spec.textColorHex,
                hexBinding: Binding(
                    get: { spec.textColorHex },
                    set: { hex in
                        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        studio.updateTextSpec(for: id, label: "Change Text Colour", commit: false) { $0.textColorHex = trimmed }
                    }
                ),
                hexPlaceholder: "#FFFFFF",
                swatchSize: 16
            ) { hex in
                studio.updateTextSpec(for: id, label: "Change Text Colour") { $0.textColorHex = hex }
            }
            .focused($focusedField, equals: .textColor(id))
            .onSubmit { studio.onCommitPreviewedLayout("Change Text Colour") }
        }
        .disabled(!studio.isEditable)

        LuttyFormRow("Label fill", field: true) {
            LuttyColorSwatchRow(
                presets: ["#111318CC", "#1E293BD9", "#38BDF8CC", "#FFFFFFE6"],
                selectedHex: spec.backgroundHex,
                clearTitle: "None",
                onClear: {
                    studio.updateTextSpec(for: id, label: "Clear Text Fill") { $0.backgroundHex = nil }
                },
                swatchSize: 16
            ) { hex in
                studio.updateTextSpec(for: id, label: "Change Text Fill") { $0.backgroundHex = hex }
            }
        }
        .disabled(!studio.isEditable)
    }
}

// MARK: - Styles Inspector Section ("record.styles")

struct RecordStylesContent: View {
    let studio: RecordLayoutStudioAdapter

    @MainActor
    private final class StylesUIState: ObservableObject {
        @Published var showingSavePrompt = false
        @Published var newStyleName = ""
        @Published var renamingStyleID: String?
        @Published var renameDraft = ""
    }

    @StateObject private var ui = StylesUIState()

    var body: some View {
        // UX-113: Styles always edits the active canvas / Layout Parts selection (no independent Target picker).
        let targetID: String? = {
            guard let id = studio.selectedPartID,
                  studio.layout.slot(id: id, aspectClass: studio.aspectClass) != nil
                  || studio.layout.customPart(id: id) != nil else {
                return nil
            }
            return id
        }()

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if let targetID {
                // 1. Copy / Paste / Save Style Bar
                HStack(spacing: 6) {
                    LuttyIconButton(title: "Copy", systemImage: "doc.on.doc", detail: "Copy styling from the selected part.", showsTitle: true) {
                        studio.onCopyStyle(targetID)
                    }
                    LuttyIconButton(title: "Paste", systemImage: "doc.on.clipboard", detail: "Paste copied styling onto the selected part.", showsTitle: true) {
                        studio.onPasteStyle(targetID)
                    }
                    .disabled(studio.copiedStyle == nil || !studio.isEditable)
                    LuttyIconButton(title: "Save…", systemImage: "plus.circle", detail: "Save this part’s look as a reusable style.", showsTitle: true) {
                        ui.newStyleName = "\(studio.partName(for: targetID)) Style"
                        ui.showingSavePrompt.toggle()
                    }
                    .disabled(!studio.isEditable)
                }

                if ui.showingSavePrompt {
                    RecordInlineNamePrompt(
                        placeholder: "Style name",
                        text: $ui.newStyleName,
                        onCommit: { name in
                            studio.onSaveStyle(targetID, name)
                            ui.showingSavePrompt = false
                        },
                        onCancel: { ui.showingSavePrompt = false }
                    )
                }

                // 2. Presets (Built-in + Saved)
                LuttyDisclosure(
                    "Presets",
                    id: "record.styles.presets",
                    level: .group
                ) {
                    LargeIconMenu(columns: 2, spacing: 6) {
                        ForEach(RecordPartStyle.builtIn) { style in
                            LargeIconButton(
                                title: style.name,
                                isSelected: studio.styleID(of: targetID) == style.id,
                                size: .compact
                            ) {
                                studio.onApplyStyle(style, targetID)
                            } icon: {
                                stylePreviewBadge(style)
                                    .frame(width: 34, height: 24)
                            }
                        }
                    }
                    .disabled(!studio.isEditable)

                    if !studio.userStyles.isEmpty {
                        LuttyGroupLabel("Saved Part Styles", detail: "\(studio.userStyles.count)")
                        ForEach(studio.userStyles) { style in
                            userStyleRow(style, targetID: targetID)
                        }
                        .disabled(!studio.isEditable)
                    }
                }

                // 3. Shape & Opacity
                LuttyDisclosure(
                    "Shape & Opacity",
                    id: "record.styles.shape",
                    level: .group
                ) {
                    shapeControls(for: targetID)

                    LuttySlider(
                        title: "Opacity",
                        value: Binding(
                            get: { studio.opacity(of: targetID) },
                            set: { studio.setOpacity($0, for: targetID, commit: false) }
                        ),
                        range: 0.0...1.0,
                        step: 0.02,
                        readout: "\(Int((studio.opacity(of: targetID) * 100).rounded()))%",
                        resetTo: 1.0,
                        onEditingChanged: { editing in
                            if !editing {
                                studio.onCommitPreviewedLayout("Adjust Opacity")
                            }
                        }
                    )
                    .disabled(!studio.isEditable)

                    LuttyPicker("Backdrop", selection: Binding(
                        get: { studio.backdropStyle(of: targetID) },
                        set: { studio.setBackdrop($0, for: targetID) }
                    ), choices: CompositeBackdropStyle.allCases.map { LuttyChoice($0, $0.displayName) })
                    .disabled(!studio.isEditable)
                }

                // 4. Border & Shadow
                LuttyDisclosure(
                    "Border & Shadow",
                    id: "record.styles.borderShadow",
                    level: .group
                ) {
                    solidBorderControls(for: targetID)
                    shadowControls(for: targetID)
                }

                // 5. Alpha-Cutout Visual Border
                LuttyDisclosure(
                    "Visual Border",
                    id: "record.styles.frame",
                    detail: studio.visualBorder(of: targetID) == nil ? "None" : "Active",
                    level: .group
                ) {
                    visualBorderControls(for: targetID)
                }
            } else {
                Text("Select a part on the stage")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    @ViewBuilder
    private func stylePreviewBadge(_ style: RecordPartStyle) -> some View {
        let shape = style.shape ?? .rounded(cornerFraction: 0.08)
        let size = shape == .circle ? CGSize(width: 24, height: 24) : CGSize(width: 34, height: 22)
        ZStack {
            RecordSlotShape(shape: shape)
                .fill(style.backdropStyle == .frostedGlass ? Color.white.opacity(0.22)
                      : (style.backdropStyle == .darkCard ? Color.black.opacity(0.65) : LuttyTheme.raised))
            if let border = style.border {
                RecordSlotShape(shape: shape)
                    .strokeBorder(RecordStudioAssetCache.color(fromHex: border.colorHex), lineWidth: max(1, CGFloat(border.widthFraction) * 80))
            }
            if let vb = style.visualBorder,
               let img = RecordStudioAssetCache.visualBorderImage(for: vb, pixelSize: CGSize(width: 64, height: 64), baseDirectory: studio.baseDirectory) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .opacity(vb.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func userStyleRow(_ style: RecordPartStyle, targetID: String) -> some View {
        let active = studio.styleID(of: targetID) == style.id
        return LuttyListRow(isSelected: active, horizontalPadding: 8, verticalPadding: 5) {
            if ui.renamingStyleID == style.id {
                RecordInlineNamePrompt(
                    placeholder: "Style name",
                    saveTitle: "OK",
                    text: $ui.renameDraft,
                    onCommit: { name in
                        studio.onRenameStyle(style.id, name)
                        ui.renamingStyleID = nil
                    },
                    onCancel: { ui.renamingStyleID = nil }
                )
            } else {
                HStack(spacing: 6) {
                    Button {
                        studio.onApplyStyle(style, targetID)
                    } label: {
                        HStack(spacing: 6) {
                            stylePreviewBadge(style)
                                .scaleEffect(0.72)
                                .frame(width: 24, height: 18)
                            Text(style.name)
                                .font(LuttyTheme.secondaryFont.weight(active ? .semibold : .regular))
                                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        ui.renamingStyleID = style.id
                        ui.renameDraft = style.name
                    } label: {
                        Image(systemName: "pencil")
                            .font(LuttyTheme.captionFont)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Rename Style", detail: "Change the name of this saved style.")
                    .accessibilityLabel("Rename \(style.name)")

                    Button {
                        studio.onDeleteStyle(style.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(LuttyTheme.captionFont)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.error)
                    .accessibilityLabel("Delete \(style.name)")
                    .optionTooltip("Delete Style", detail: "Delete this saved style from your library.")
                }
            }
        }
    }

    @ViewBuilder
    private func shapeControls(for targetID: String) -> some View {
        let currentShape = studio.shape(of: targetID) ?? .rectangle
        let currentKind = RecordStudioShapeKind.from(currentShape)
        let cornerFraction: Double = switch currentShape {
        case let .rounded(f), let .squircle(f): f
        default: 0.08
        }

        LuttyPicker("Shape", selection: Binding(
            get: { currentKind },
            set: { kind in
                studio.setShape(kind.makeShape(cornerFraction: cornerFraction), for: targetID)
            }
        ), choices: RecordStudioShapeKind.allCases.map { LuttyChoice($0, $0.rawValue) })
        .disabled(!studio.isEditable)

        if currentKind == .rounded || currentKind == .squircle {
            LuttySlider(
                title: "Corner radius",
                value: Binding(
                    get: { cornerFraction },
                    set: { frac in
                        let updated: CompositeSlotShape = currentKind == .squircle
                            ? .squircle(cornerFraction: frac)
                            : .rounded(cornerFraction: frac)
                        studio.setShape(updated, for: targetID, commit: false)
                    }
                ),
                range: 0.0...0.5,
                step: 0.01,
                readout: "\(Int((cornerFraction * 100).rounded()))%",
                resetTo: currentKind == .squircle ? CompositeSlotShape.defaultSquircleCornerFraction : 0.06,
                onEditingChanged: { editing in
                    if !editing {
                        studio.onCommitPreviewedLayout("Adjust Corner Radius")
                    }
                }
            )
            .disabled(!studio.isEditable)
        }
    }

    @ViewBuilder
    private func solidBorderControls(for targetID: String) -> some View {
        let currentBorder = studio.border(of: targetID)
        let widthFrac = currentBorder?.widthFraction ?? 0.0
        let colorHex = currentBorder?.colorHex ?? "#FFFFFF"

        VStack(alignment: .leading, spacing: 6) {
            LuttySlider(
                title: "Solid border",
                value: Binding(
                    get: { widthFrac },
                    set: { w in
                        if w <= 0.0005 {
                            studio.setSolidBorder(nil, for: targetID, commit: false)
                        } else {
                            studio.setSolidBorder(CompositeSlotBorder(widthFraction: w, colorHex: colorHex), for: targetID, commit: false)
                        }
                    }
                ),
                range: 0.0...0.03,
                step: 0.001,
                readout: widthFrac <= 0.0005 ? "Off" : String(format: "%.1f%%", widthFrac * 100),
                resetTo: 0.0,
                onEditingChanged: { editing in
                    if !editing {
                        studio.onCommitPreviewedLayout("Edit Solid Border")
                    }
                }
            )

            if widthFrac > 0.0005 {
                LuttyFormRow("Border colour", field: true) {
                    LuttyColorSwatchRow(
                        presets: ["#FFFFFF", "#2A2E37", "#38BDF8", "#A855F7", "#F43F5E", "#FACC15"],
                        selectedHex: colorHex,
                        swatchSize: 16
                    ) { hex in
                        studio.setSolidBorder(CompositeSlotBorder(widthFraction: widthFrac, colorHex: hex), for: targetID)
                    }
                }
            }
        }
        .disabled(!studio.isEditable)
    }

    @ViewBuilder
    private func shadowControls(for targetID: String) -> some View {
        let currentShadow = studio.shadow(of: targetID)
        let preset = RecordStudioShadowPreset.matching(currentShadow)

        LuttyPicker("Shadow", selection: Binding(
            get: { preset },
            set: { chosen in studio.setShadow(chosen.spec, for: targetID) }
        ), choices: RecordStudioShadowPreset.allCases.map { LuttyChoice($0, $0.rawValue) })
        .disabled(!studio.isEditable)
    }

    @ViewBuilder
    private func visualBorderControls(for targetID: String) -> some View {
        let current = studio.visualBorder(of: targetID)

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if current != nil {
                HStack {
                    Spacer(minLength: 0)
                    Button("Clear Frame") {
                        studio.setVisualBorder(nil, for: targetID)
                    }
                    .font(LuttyTheme.captionFont)
                    .buttonStyle(LuttyButtonStyle(compact: true))
                }
            }

            LargeIconMenu(columns: 2, spacing: 6) {
                LargeIconButton(
                    title: "No Frame",
                    systemImage: "nosign",
                    isSelected: current == nil,
                    size: .compact
                ) {
                    studio.setVisualBorder(nil, for: targetID)
                }

                ForEach(RecordBuiltInBorders.catalog) { item in
                    let selected = current?.assetID == item.id && current?.relativePath == nil
                    let previewImg = RecordStudioAssetCache.visualBorderImage(
                        for: VisualBorderSpec(assetID: item.id),
                        pixelSize: CGSize(width: 96, height: 96),
                        baseDirectory: studio.baseDirectory
                    )
                    LargeIconButton(
                        title: item.title,
                        isSelected: selected,
                        size: .compact
                    ) {
                        var next = current ?? VisualBorderSpec()
                        next.assetID = item.id
                        next.relativePath = nil
                        studio.setVisualBorder(next, for: targetID)
                    } icon: {
                        if let previewImg {
                            Image(nsImage: previewImg)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(height: 24)
                        } else {
                            Image(systemName: "square.dashed")
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .frame(height: 24)
                        }
                    }
                }
            }

            LuttyIconButton(
                title: current?.relativePath != nil ? "Replace Frame Image…" : "Import Frame Image…",
                systemImage: "photo.badge.plus",
                detail: "Attach any transparent alpha-cutout PNG, WebP, HEIC, or SVG frame above this part.",
                showsTitle: true
            ) {
                studio.presentVisualBorderPanel(for: targetID)
            }

            if let spec = current {
                if let relPath = spec.relativePath {
                    LuttyValueRow("Custom asset", value: URL(fileURLWithPath: relPath).lastPathComponent)
                }

                LuttySlider(
                    title: "Inset / Outset",
                    value: Binding(
                        get: { spec.insetFraction },
                        set: { val in
                            var next = spec
                            next.insetFraction = val
                            studio.setVisualBorder(next, for: targetID, commit: false)
                        }
                    ),
                    range: VisualBorderSpec.insetRange,
                    step: 0.01,
                    readout: String(format: "%+.0f%%", spec.insetFraction * 100),
                    resetTo: 0.0,
                    onEditingChanged: { editing in
                        if !editing { studio.onCommitPreviewedLayout("Adjust Visual Border Inset") }
                    }
                )

                LuttySlider(
                    title: "Border scale",
                    value: Binding(
                        get: { spec.scale },
                        set: { val in
                            var next = spec
                            next.scale = val
                            studio.setVisualBorder(next, for: targetID, commit: false)
                        }
                    ),
                    range: VisualBorderSpec.scaleRange,
                    step: 0.02,
                    readout: "\(Int((spec.scale * 100).rounded()))%",
                    resetTo: 1.0,
                    onEditingChanged: { editing in
                        if !editing { studio.onCommitPreviewedLayout("Adjust Visual Border Scale") }
                    }
                )

                LuttySlider(
                    title: "Border opacity",
                    value: Binding(
                        get: { spec.opacity },
                        set: { val in
                            var next = spec
                            next.opacity = val
                            studio.setVisualBorder(next, for: targetID, commit: false)
                        }
                    ),
                    range: VisualBorderSpec.opacityRange,
                    step: 0.02,
                    readout: "\(Int((spec.opacity * 100).rounded()))%",
                    resetTo: 1.0,
                    onEditingChanged: { editing in
                        if !editing { studio.onCommitPreviewedLayout("Adjust Visual Border Opacity") }
                    }
                )

                LuttyFormRow("Tint", field: true) {
                    LuttyColorSwatchRow(
                        presets: ["#38BDF8", "#A855F7", "#F43F5E", "#22C55E", "#F59E0B", "#FFFFFF"],
                        selectedHex: spec.tintHex,
                        clearTitle: "None",
                        onClear: {
                            var next = spec
                            next.tintHex = nil
                            studio.setVisualBorder(next, for: targetID)
                        },
                        swatchSize: 16
                    ) { hex in
                        var next = spec
                        next.tintHex = hex
                        studio.setVisualBorder(next, for: targetID)
                    }
                }
            }
        }
        .disabled(!studio.isEditable)
    }
}
