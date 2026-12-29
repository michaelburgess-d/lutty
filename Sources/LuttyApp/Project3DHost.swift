import LuttyDesignSystem
import LuttyCore
import LuttyFoundation
import LuttyProject
import SwiftUI

extension Workspace {
    func showProject3D(_ photos: [URL]) {
        guard let project = activeProject, project.kind == .mediaEdit, !project.isReadOnly,
              !projectSession.isTransitioning, !isCaptureSession else { return }
        if playing { stopTransport() }
        if spatial.busy, spatial.project == project.packageURL {
            spatial.presented = true
        } else {
            spatial.open(project: project.packageURL, urls: photos)
        }
    }
}

struct Project3DButton: View {
    @ObservedObject var workspace: Workspace
    let browsing: Bool

    var body: some View {
        if workspace.activeProject?.kind == .mediaEdit, workspace.activeProject?.isReadOnly == false, !workspace.isCaptureSession {
            let selected = workspace.selectedTargets
            let photos = browsing ? [] : VirtualCopyKey.mediaFiles(of: workspace.media.filter {
                selected.contains($0) && MediaFormats.isStill($0.mediaFile)
            })
            let available = browsing || photos.count >= 3
            LuttyIconButton(
                title: browsing ? "Open 3D…" : "Make 3D Model…",
                systemImage: "cube",
                detail: browsing ? "Reopen 3D work in this project or try the sample room."
                    : available ? "Check \(photos.count) original photos for overlap and sharpness."
                    : "Select at least three overlapping photos of one object.",
                showsTitle: true
            ) { workspace.showProject3D(photos) }
            .disabled(!available || workspace.projectSession.isTransitioning)
            .accessibilityIdentifier(browsing ? "lutty.collections.spatial" : "lutty.media.selection.spatial")
        }
    }
}

/// Stay mounted while changing inspectors, including after dismissing a running job.
struct Project3DHost: View {
    let workspace: Workspace
    @ObservedObject var controller: SpatialController
    @SpatialState private var job: UUID? = nil

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .sheet(isPresented: $controller.presented) {
                SpatialWorkspaceView(controller: controller)
                    .environmentObject(workspace)
            }
            .onChange(of: controller.busy, initial: true) { _, busy in
                if busy, job == nil, let project = workspace.activeProject {
                    job = workspace.jobs.start("3D", kind: .analysis, detail: controller.status,
                        scope: project.displayName, sourceDestination: .spatial(project.id),
                        cancellation: { [weak controller = controller] in controller?.cancel() })
                } else if !busy, let id = job {
                    workspace.jobs.finish(id, state: controller.cancelled ? .cancelled : controller.problem == nil ? .completed : .failed, detail: controller.status)
                    job = nil
                }
            }
            .onChange(of: controller.progress) { _, progress in
                if let job, let progress { workspace.jobs.updateFraction(job, fraction: progress) }
            }
            .onChange(of: controller.revision) { _, _ in
                if workspace.activeProject?.packageURL == controller.project {
                    workspace.projectSession.markUserMutation()
                }
            }
            .onChange(of: controller.status) { _, detail in
                if let job { workspace.jobs.update(job, detail: detail) }
            }
    }
}

/// Keep SwiftUI bindings backed by Lutty's state boxes on Command Line Tools builds.
@MainActor @propertyWrapper
struct SpatialState<Value>: DynamicProperty {
    @StateObject private var box: ValueBox<Value>

    init(wrappedValue: Value) {
        _box = StateObject(wrappedValue: ValueBox(wrappedValue))
    }

    var wrappedValue: Value {
        get { box.value }
        nonmutating set { box.value = newValue }
    }

    var projectedValue: Binding<Value> { $box.value }
}
