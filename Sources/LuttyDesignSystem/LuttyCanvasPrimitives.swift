import CoreGraphics
import LuttyCore
import SwiftUI
import LuttyComposite

// MARK: - Aspect-Fit Geometry Helpers (Plan 100)

extension CGSize {
    /// Returns the largest size with `self`'s aspect ratio that fits within `container`.
    package func aspectFit(in container: CGSize) -> CGSize {
        guard width > 0, height > 0, container.width > 0, container.height > 0 else { return .zero }
        return Self.aspectFit(aspectRatio: width / height, in: container)
    }

    /// Returns the largest size with `aspectRatio` (`width / height`) that fits within `container`.
    package static func aspectFit(aspectRatio: CGFloat, in container: CGSize) -> CGSize {
        guard aspectRatio > 0, aspectRatio.isFinite,
              container.width > 0, container.height > 0 else { return .zero }
        let containerAspect = container.width / container.height
        if containerAspect > aspectRatio {
            let h = container.height
            return CGSize(width: h * aspectRatio, height: h)
        } else {
            let w = container.width
            return CGSize(width: w, height: w / aspectRatio)
        }
    }
}

extension CGRect {
    /// Returns a centered rect with `aspectRatio` (`width / height`) fitted inside `container`.
    package static func aspectFit(aspectRatio: CGFloat, in container: CGRect) -> CGRect {
        let fitted = CGSize.aspectFit(aspectRatio: aspectRatio, in: container.size)
        return CGRect(
            x: container.midX - fitted.width * 0.5,
            y: container.midY - fitted.height * 0.5,
            width: fitted.width,
            height: fitted.height
        )
    }

    /// Returns a centered rect with `size`'s aspect ratio fitted inside `container`.
    package static func aspectFit(size: CGSize, in container: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        return aspectFit(aspectRatio: size.width / size.height, in: container)
    }
}

// MARK: - 8-Point Resize Handles (Plan 100)

extension CompositeResizeHandle {
    /// Anchor position of this resize handle on `rect`.
    package func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    package var accessibilityTitle: String {
        switch self {
        case .topLeft: "Top-left resize handle"
        case .top: "Top resize handle"
        case .topRight: "Top-right resize handle"
        case .right: "Right resize handle"
        case .bottomRight: "Bottom-right resize handle"
        case .bottom: "Bottom resize handle"
        case .bottomLeft: "Bottom-left resize handle"
        case .left: "Left resize handle"
        }
    }
}

/// Visual glyph for a single corner or edge resize handle inside an interactive hit box.
package struct LuttyResizeHandleGlyph: View {
    package let handle: CompositeResizeHandle
    package var tint: Color = LuttyTheme.accent
    package var hitSize: CGFloat = 18

    package var body: some View {
        ZStack {
            Color.clear.frame(width: hitSize, height: hitSize)
            if handle.isCorner {
                Circle()
                    .fill(Color.white)
                    .overlay { Circle().stroke(tint, lineWidth: 1.5) }
                    .frame(width: 9, height: 9)
            } else {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius * 0.4)
                    .fill(Color.white)
                    .overlay {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius * 0.4)
                            .stroke(tint, lineWidth: 1.5)
                    }
                    .frame(
                        width: (handle == .top || handle == .bottom) ? 12 : 7,
                        height: (handle == .left || handle == .right) ? 12 : 7
                    )
            }
        }
        .contentShape(Rectangle())
    }

    package init(
        handle: CompositeResizeHandle,
        tint: Color = LuttyTheme.accent,
        hitSize: CGFloat = 18
    ) {
        self.handle = handle
        self.tint = tint
        self.hitSize = hitSize
    }
}

/// Tracks active handle drag state so cancelled drags fire `onDragCancelled` without using `@State`.
@MainActor
private final class LuttyResizeHandleDragTracker: ObservableObject {
    var activeHandle: CompositeResizeHandle?
    var didEndNormally = false
}

/// Shared 8-point corner/edge resize handle overlay used across Composite Stage, Regions Editor,
/// and Record Layout Editor Canvas.
package struct LuttyResizeHandles: View {
    package let rect: CGRect
    package var tint: Color = LuttyTheme.accent
    package var hitSize: CGFloat = 18
    package var onDragChanged: ((CompositeResizeHandle, DragGesture.Value) -> Void)? = nil
    package var onDragEnded: ((CompositeResizeHandle, DragGesture.Value) -> Void)? = nil
    package var onDragCancelled: (() -> Void)? = nil
    package var onDoubleTap: ((CompositeResizeHandle) -> Void)? = nil

    @GestureState private var isDragging = false
    @StateObject private var dragTracker = LuttyResizeHandleDragTracker()

    package init(
        rect: CGRect,
        tint: Color = LuttyTheme.accent,
        hitSize: CGFloat = 18,
        onDragChanged: ((CompositeResizeHandle, DragGesture.Value) -> Void)? = nil,
        onDragEnded: ((CompositeResizeHandle, DragGesture.Value) -> Void)? = nil,
        onDragCancelled: (() -> Void)? = nil,
        onDoubleTap: ((CompositeResizeHandle) -> Void)? = nil
    ) {
        self.rect = rect
        self.tint = tint
        self.hitSize = hitSize
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onDragCancelled = onDragCancelled
        self.onDoubleTap = onDoubleTap
    }

    package var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(CompositeResizeHandle.allCases, id: \.self) { handle in
                handleView(for: handle)
            }
        }
        .onChange(of: isDragging) { _, active in
            if !active {
                if !dragTracker.didEndNormally, dragTracker.activeHandle != nil {
                    dragTracker.activeHandle = nil
                    onDragCancelled?()
                }
                dragTracker.didEndNormally = false
            }
        }
        .onDisappear {
            if !dragTracker.didEndNormally, dragTracker.activeHandle != nil {
                dragTracker.activeHandle = nil
                onDragCancelled?()
            }
        }
    }

    @ViewBuilder
    private func handleView(for handle: CompositeResizeHandle) -> some View {
        let positioned = LuttyResizeHandleGlyph(handle: handle, tint: tint, hitSize: hitSize)
            .position(handle.point(in: rect))
        if onDragChanged != nil || onDragEnded != nil || onDoubleTap != nil {
            let withDoubleTap = Group {
                if let onDoubleTap {
                    positioned
                        .onTapGesture(count: 2) { onDoubleTap(handle) }
                        .accessibilityLabel(handle.accessibilityTitle)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(named: "Reset") { onDoubleTap(handle) }
                } else {
                    positioned
                }
            }
            if onDragChanged != nil || onDragEnded != nil {
                withDoubleTap.gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .updating($isDragging) { _, state, _ in
                            state = true
                        }
                        .onChanged { value in
                            dragTracker.activeHandle = handle
                            dragTracker.didEndNormally = false
                            onDragChanged?(handle, value)
                        }
                        .onEnded { value in
                            dragTracker.didEndNormally = true
                            dragTracker.activeHandle = nil
                            onDragEnded?(handle, value)
                        }
                )
            } else {
                withDoubleTap
            }
        } else {
            positioned.allowsHitTesting(false)
        }
    }
}
