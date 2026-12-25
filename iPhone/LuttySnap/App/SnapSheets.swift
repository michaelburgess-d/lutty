import LuttyCore
import SwiftUI
import UIKit

/// The system share sheet. It does all the sending.
struct ShareSheet: UIViewControllerRepresentable {
    var file: URL
    var finish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, _ in finish(completed) }
        return sheet
    }

    func updateUIViewController(_ sheet: UIActivityViewController, context: Context) {}
}

/// Everything shared or saved lately, ready to be made again.
struct SentView: View {
    var model: SnapModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.sent.isEmpty {
                    ContentUnavailableView("Nothing Sent Yet", systemImage: "clock.arrow.circlepath",
                                           description: Text("What you share or save appears here with its look, shape and trim."))
                } else {
                    List {
                        ForEach(model.sent) { item in
                            Button {
                                dismiss()
                                Task { await model.open(item) }
                            } label: { row(item) }
                            .foregroundStyle(SnapTheme.primary)
                        }
                        .onDelete { rows in
                            let items = rows.map { model.sent[$0] }
                            Task { for item in items { await model.forget(item) } }
                        }
                    }
                }
            }
            .navigationTitle("Sent")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ item: SentItem) -> some View {
        HStack(spacing: 12) {
            SentThumbnail(item: item, library: model.library)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.edit.stockLook?.title ?? "No look").font(.body.weight(.medium))
                Text(item.edit.shape.title + (item.edit.trimStart != nil || item.edit.trimEnd != nil ? ", trimmed" : ""))
                    .font(.footnote).foregroundStyle(.secondary)
                Text(item.date, format: .dateTime.weekday().day().month().hour().minute()).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SentThumbnail: View {
    var item: SentItem
    var library: any SnapLibrary
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            SnapTheme.surface
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } else { Image(systemName: "photo") }
        }
        .frame(width: 56, height: 56)
        .clipShape(.rect(cornerRadius: 8))
        .task { if let found = await library.item(item.photo) { image = await library.thumbnail(found, side: 168) } }
    }
}

/// Says why Snap needs all photos, before iOS asks.
struct WelcomeView: View {
    var model: SnapModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Your newest photo, ready to send").font(.title2.weight(.semibold))
                Text("Snap opens with the last photo or clip you took. For that it needs to see all your photos: with only some of them, new ones would be missing.")
                Text("Your photos stay on this phone. Snap has no account, sends nothing by itself, and never changes or deletes an original.")
                    .foregroundStyle(SnapTheme.secondary)
                Button { Task { await model.allowPhotos() } } label: {
                    Text("Continue")
                        .font(.body.weight(.semibold)).foregroundStyle(SnapTheme.accentInk)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(SnapTheme.accent, in: .rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                Button("Choose photos one at a time instead") { Task { await model.skipPhotos() } }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(24)
        }
        .background(SnapTheme.panel)
        .preferredColorScheme(.dark)
    }
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    private static let topics: [(title: String, icon: String, steps: [String])] = [
        ("Send a photo", "photo", [
            "Open Snap. The newest photo is already there, with the last look you used.",
            "Swipe across it for another look. Hold it to see the original.",
            "Tap Share, then the person.",
        ]),
        ("Send a clip", "video", [
            "Tap Trim and drag the ends. The picture shows the frame where the clip will start or end.",
            "Switch Sound off if you don't want it.",
            "Tap Share, then the person.",
        ]),
        ("Post to Instagram", "crop", [
            "Tap Shape, then 4:5 for a post or 9:16 for a story.",
            "Drag the picture to move the crop.",
            "Tap Share and choose Instagram, or tap Save to Photos.",
        ]),
        ("Send something again", "clock.arrow.circlepath", [
            "Tap Sent at the top and choose it. Its look, shape and trim come back.",
        ]),
        ("Open Snap with the Action button", "button.programmable", [
            "Open Settings, then Action Button.",
            "Swipe to Shortcut and choose Open Newest from Lutty Snap.",
        ]),
        ("If new photos are missing", "lock", [
            "Open Settings, then Apps, then Lutty Snap, then Photos.",
            "Choose Full Access.",
        ]),
        ("What leaves your phone", "hand.raised", [
            "Only what you share, to where you share it.",
            "Location, serial numbers and your name are left out of the file.",
            "Originals are never changed.",
        ]),
    ]

    var body: some View {
        NavigationStack {
            List(Self.topics, id: \.title) { topic in
                Section {
                    ForEach(topic.steps, id: \.self) { Text($0) }
                } header: {
                    Label(topic.title, systemImage: topic.icon)
                }
            }
            .navigationTitle("Help")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}
