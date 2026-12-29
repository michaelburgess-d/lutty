import AppKit
import LuttyDesignSystem
import LuttyProject
import SwiftUI

enum SpatialTool: String, CaseIterable, Identifiable {
    case models = "Models", mesh = "Convert", survey = "Points", level = "Scene"
    case gallery = "Gallery", review = "Review", sites = "Websites", splat = "Splats"
    var id: Self { self }
    var detail: String {
        switch self {
        case .models: "Reconstruct from photos or video"
        case .mesh: "Import and optimise a model"
        case .survey: "Measure and filter a point cloud"
        case .level: "Prepare an interactive scene"
        case .gallery: "Publish a tour or render a model"
        case .review: "Review a selected model’s views, coverage and privacy"
        case .sites: "Open a saved website on this Mac"
        case .splat: "Experiment with a Gaussian overlay"
        }
    }
}

struct SpatialWebsites: View {
    @ObservedObject var controller: SpatialController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Websites on this Mac").font(.title2.bold())
                Spacer()
                Button("Open Website…", action: controller.choosePreview)
                    .buttonStyle(.borderedProminent).disabled(controller.busy)
            }
            Text("Choose a Lutty website folder or portable HTML. Removing a link leaves the files in place.")
                .foregroundStyle(.secondary)
            List {
                ForEach(controller.sites, id: \.self) { url in
                    HStack(spacing: 14) {
                        Image(systemName: "globe").foregroundStyle(LuttyTheme.accent)
                        VStack(alignment: .leading) {
                            Text(url.lastPathComponent).font(.headline)
                            Text(url.deletingLastPathComponent().path).lineLimit(1)
                                .truncationMode(.middle).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Preview") { controller.previewSaved(url) }.disabled(controller.busy)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Button("Remove Link") { controller.forget(url) }
                    }.buttonStyle(.borderless).padding(.vertical, 6)
                }
            }
            .overlay {
                if controller.sites.isEmpty {
                    ContentUnavailableView("No recent websites", systemImage: "globe",
                        description: Text("Sites you export or open appear here."))
                }
            }
        }.padding(20)
    }
}
