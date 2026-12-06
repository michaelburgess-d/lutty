import AppKit
import LuttyCore
import SwiftUI

/// Settings › Models: what each on-device model is for, whether it is installed, what it uses on disk, and its
/// licence. Downloads run through `ModelStoreController`, so they also show in the Jobs tray and in any inline
/// prompt for the same model.
struct ModelsSettingsView: View {
    @ObservedObject var controller: ModelStoreController

    var body: some View {
        let downloaded = controller.models.filter {
            $0.downloadPackage != nil && controller.isInstalled($0.id) && !controller.isBundled($0.id)
        }
        let available = controller.models.filter {
            $0.downloadPackage != nil && !controller.isInstalled($0.id) && !controller.isBundled($0.id)
        }
        let builtIn = controller.models.filter {
            $0.downloadPackage == nil || controller.isBundled($0.id)
        }
        VStack(alignment: .leading, spacing: 14) {
            // section-inventory: header. The privacy note introduces the whole Models section and stays visible
            // while its sections are collapsed.
            privacyBanner
            LuttyDisclosure("Storage", id: "settings.models.storage", systemImage: "internaldrive",
                            detail: ModelFormat.bytes(controller.totalInstalledBytes), busy: controller.refreshing) {
                storage
            }
            LuttyDisclosure("Downloaded", id: "settings.models.downloaded", systemImage: "checkmark.circle",
                            detail: "\(downloaded.count)") {
                rows(downloaded, empty: "No models downloaded yet. Features download the model they need the "
                     + "first time you use them.")
            }
            LuttyDisclosure("Available", id: "settings.models.available", systemImage: "arrow.down.circle",
                            detail: "\(available.count)") {
                rows(available, empty: "Every model is bundled or downloaded.")
            }
            LuttyDisclosure("Built-in & macOS", id: "settings.models.builtIn", systemImage: "cpu",
                            detail: "\(builtIn.count)") {
                rows(builtIn, empty: "")
            }
        }
        .task { await controller.refresh() }
        .sheet(item: $controller.acknowledgements) { request in
            AcknowledgementsView(controller: controller, focus: request.modelID)
        }
    }

    private var privacyBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.shield")
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityHidden(true)
            (Text("Private and on-device.").fontWeight(.semibold)
                + Text(" On-device models process your photos, videos, and audio locally on this Mac. "
                       + "For these models, network access is used only to download verified model files."))
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            OnDeviceBadge()
        }
        .padding(10)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LuttyTheme.divider, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var storage: some View {
        let remaining = controller.downloadAllBytes
        let candidates = controller.downloadAllCandidates.count
        return VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                value("Downloaded models", ModelFormat.bytes(controller.totalInstalledBytes))
                if controller.totalPartialBytes > 0 {
                    value("Partial downloads", ModelFormat.bytes(controller.totalPartialBytes))
                }
                if controller.totalStagingBytes > 0 {
                    value("Temporary files", ModelFormat.bytes(controller.totalStagingBytes))
                }
                value("Available on volume", controller.availableVolumeBytes.map(ModelFormat.bytes) ?? "—")
            }
            if controller.isOffline {
                Label("Offline — connect to download models. Installed and built-in models work as usual.",
                      systemImage: "wifi.slash")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: candidates == 0 ? "Download All" : "Download All · \(ModelFormat.bytes(remaining))",
                                systemImage: "arrow.down.circle",
                                detail: candidates == 0 ? "Every model this Mac supports is downloaded or downloading."
                                    : "Downloads \(candidates) model\(candidates == 1 ? "" : "s") one at a time, for "
                                    + "offline work. Each shows in Background Jobs.",
                                prominent: candidates > 0, showsTitle: true) {
                    controller.downloadAll()
                }
                .disabled(candidates == 0 || controller.isOffline)
                .accessibilityIdentifier("lutty.settings.models.downloadAll")
                if controller.hasActiveDownloads {
                    LuttyIconButton(title: "Cancel All", systemImage: "xmark.circle",
                                    detail: "Stops every model download. Downloaded bytes are kept, so downloads resume.",
                                    showsTitle: true) {
                        controller.cancelAll()
                    }
                }
            }
            HStack(spacing: 8) {
                LuttyIconButton(title: controller.verifying ? "Verifying…" : "Verify Installed",
                                systemImage: "checkmark.shield",
                                detail: "Checks each installed and bundled Core ML model against its pinned SHA-256 "
                                    + "digests. A damaged download shows Repair.", showsTitle: true) {
                    Task { await controller.verifyInstalled() }
                }
                .disabled(controller.verifying || controller.models.allSatisfy {
                    $0.downloadPackage == nil || (!controller.isInstalled($0.id) && !controller.isBundled($0.id))
                })
                .accessibilityIdentifier("lutty.settings.models.verify")
                if controller.verifying { ProgressView().controlSize(.small) }
            }
            if let summary = controller.verificationSummary {
                Text(summary)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LuttyIconButton(title: "Licences & Acknowledgements…", systemImage: "doc.text",
                            detail: "Every model’s licence, upstream source and full notice.", showsTitle: true) {
                controller.showAcknowledgements()
            }
            .accessibilityIdentifier("lutty.settings.models.licences")
            Text("Models ≤ 100 MB ship bundled in Lutty. Larger models are fetched from pinned HTTPS URLs and verified by SHA-256.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func value(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().foregroundStyle(LuttyTheme.secondary)
        }
        .font(LuttyTheme.secondaryFont)
        .frame(minHeight: 24)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func rows(_ models: [ModelDescriptor], empty: String) -> some View {
        if models.isEmpty {
            if !empty.isEmpty {
                Text(empty)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(models, id: \.id) { ModelSettingsRow(model: $0, controller: controller) }
            }
        }
    }
}

extension ModelStoreController {
    /// Whether a downloadable model is installed, whatever a later download or failure shows.
    func isInstalled(_ id: String) -> Bool {
        if case .installed = rows[id]?.status { return true }
        return false
    }
}

/// One model in Settings › Models: name and licence, features, version and size, status, then its action.
private struct ModelSettingsRow: View {
    let model: ModelDescriptor
    @ObservedObject var controller: ModelStoreController
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var rowState = RowModel()

    @MainActor private final class RowModel: ObservableObject {
        @Published var confirmingRemove = false
    }

    private var confirmingRemove: Bool {
        get { rowState.confirmingRemove }
        nonmutating set { rowState.confirmingRemove = newValue }
    }

    var body: some View {
        let state = controller.availability(model.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(model.displayName)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ModelLicenceBadge(spdx: model.license?.spdx ?? "macOS API") {
                    controller.showAcknowledgements(for: model.id)
                }
            }
            Text(meta)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if case .active(let activity) = state {
                HStack(alignment: .center, spacing: 6) {
                    ModelProgressBar(model: model, activity: activity)
                    if activity.phase != .cancelling {
                        LuttyIconButton(title: "Cancel \(model.displayName) download", systemImage: "xmark",
                                        detail: "Stops the download. Downloaded bytes are kept, so Download resumes.") {
                            controller.cancel(model.id)
                        }
                    }
                }
            } else {
                status(state)
                if let error = controller.rows[model.id]?.removeError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions(state)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.displayName)
    }

    /// "Smart Masks · v2.1 · 93.9 MB".
    private var meta: String {
        var parts = [ModelFormat.features(model.features)]
        if let version = model.version { parts.append(ModelFormat.version(version)) }
        if let size = model.sizeBytes { parts.append(ModelFormat.bytes(size)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func status(_ state: ModelAvailability) -> some View {
        let (text, symbol, tint): (String, String?, Color) = switch state {
        case .unknown: ("Checking…", nil, LuttyTheme.secondary)
        case .ready: (readyText, "checkmark.circle.fill", .green)
        case .missing(let partial):
            partial > 0 ? ("Partly downloaded · \(ModelFormat.bytes(partial)). Download resumes.", nil, LuttyTheme.secondary)
                : ("Not downloaded", nil, LuttyTheme.secondary)
        case .needsRepair(let reason): ("Needs repair · \(reason)", "exclamationmark.triangle.fill", .orange)
        case .unavailable(let reason): (reason, "info.circle", LuttyTheme.secondary)
        case .unsupported(let reason): (reason, "info.circle", LuttyTheme.secondary)
        case .offline:
            (ModelStoreController.message(for: .offline, model: model), "wifi.slash", LuttyTheme.secondary)
        case .lowDisk(let required, let available):
            (ModelStoreController.message(for: .lowDisk(required: required, available: available), model: model),
             "exclamationmark.triangle.fill", .orange)
        case .failed(let message, _): (message, "exclamationmark.triangle.fill", .orange)
        case .active(let activity): (activity.caption, nil, LuttyTheme.secondary)
        }
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            if let symbol { Image(systemName: symbol).foregroundStyle(tint) }
        }
        .labelStyle(StatusLabelStyle(showsIcon: symbol != nil))
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(LuttyTheme.primary)
        .accessibilityElement(children: .combine)
    }

    private var readyText: String {
        if controller.isBundled(model.id) {
            if case .download = model.delivery {
                let bytes = controller.rows[model.id]?.bundledBytes ?? 0
                let size = bytes > 0 ? bytes : (model.sizeBytes ?? 0)
                return size > 0 ? "Bundled in app · \(ModelFormat.bytes(size))" : "Bundled in app"
            }
            return "Built-in · Bundled in app"
        }
        switch model.delivery {
        case .bundled: return "Built-in · Bundled in app"
        case .system: return "Built-in · Provided by macOS"
        case .download:
            if let bytes = controller.rows[model.id]?.installedBytes, bytes > 0 {
                return "Installed · \(ModelFormat.bytes(bytes)) on disk"
            } else {
                return "Installed"
            }
        }
    }

    @ViewBuilder
    private func actions(_ state: ModelAvailability) -> some View {
        if model.downloadPackage != nil && !controller.isBundled(model.id) {
            HStack(spacing: 8) {
                switch state {
                case .ready:
                    removeButton
                case .missing(let partial):
                    downloadButton(partial > 0 ? "Resume" : "Download")
                case .needsRepair:
                    downloadButton("Repair")
                    removeButton
                case .failed(_, let partial):
                    retryButton(partial > 0 ? "Resume" : "Retry")
                case .lowDisk, .offline:
                    retryButton("Retry")
                case .unknown, .unavailable, .unsupported, .active:
                    EmptyView()
                }
            }
        }
    }

    private func downloadButton(_ title: String) -> some View {
        let size = model.sizeBytes.map(ModelFormat.bytes) ?? ""
        return LuttyIconButton(title: title, systemImage: "arrow.down.circle",
                               detail: "\(size) from a pinned HTTPS source, verified by SHA-256. Runs on this Mac.",
                               prominent: true, showsTitle: true) {
            controller.download(model.id)
        }
        .accessibilityLabel("\(title) \(model.displayName), \(size)")
        .accessibilityHint("Downloads model weights from a verified source. Runs on this Mac.")
    }

    private func retryButton(_ title: String) -> some View {
        LuttyIconButton(title: title, systemImage: "arrow.clockwise", detail: "Try downloading \(model.shortName) again.",
                        showsTitle: true) {
            controller.retry(model.id)
        }
        .accessibilityLabel("\(title) \(model.displayName) download")
    }

    private var removeButton: some View {
        LuttyIconButton(title: "Remove", systemImage: "trash",
                        detail: "Delete \(model.shortName)’s files to free space. Edits already made stay intact.",
                        role: .destructive, showsTitle: true) {
            confirmingRemove = true
        }
        .accessibilityLabel("Remove \(model.displayName)")
        .popover(isPresented: $rowState.confirmingRemove, arrowEdge: popoverEdge) {
            let bytes = controller.rows[model.id]?.installedBytes ?? model.sizeBytes ?? 0
            VStack(alignment: .leading, spacing: 10) {
                Text("Remove \(model.displayName) and free \(ModelFormat.bytes(bytes))? Existing edits stay intact.")
                    .font(LuttyTheme.secondaryFont)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { confirmingRemove = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Remove", role: .destructive) {
                        confirmingRemove = false
                        Task { await controller.remove(model.id) }
                    }
                }
            }
            .padding(12)
            .frame(width: 280)
        }
    }
}

private struct StatusLabelStyle: LabelStyle {
    let showsIcon: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if showsIcon { configuration.icon }
            configuration.title
        }
    }
}

/// Every model's licence, upstream source and verbatim notice, from Settings › Models, a licence badge or
/// Lutty Tools › Model Licences…
struct AcknowledgementsView: View {
    @ObservedObject var controller: ModelStoreController
    /// The model whose notice opens expanded and scrolled into view.
    let focus: String?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var sheet = SheetModel()

    @MainActor private final class SheetModel: ObservableObject {
        @Published var search = ""
        @Published var expanded: Set<String> = []
        @Published var notices: [String: String] = [:]
        @Published var loaded = false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Model Licences & Acknowledgements")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()
            TextField("Search notices…", text: $sheet.search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        let shown = filtered
                        if shown.isEmpty {
                            Text("No notices match.").font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        ForEach(shown, id: \.id) { model in
                            entry(model).id(model.id)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
                // A search opens every match once; each stays collapsible afterwards.
                .onChange(of: sheet.search) { _, search in
                    if !search.trimmingCharacters(in: .whitespaces).isEmpty {
                        sheet.expanded.formUnion(filtered.map(\.id))
                    }
                }
                .onChange(of: sheet.loaded) { _, loaded in
                    if loaded, let focus { proxy.scrollTo(focus, anchor: .top) }
                }
            }
        }
        .frame(width: 540, height: 480)
        .background(LuttyTheme.inspector)
        .foregroundStyle(LuttyTheme.primary)
        .task {
            if let focus { sheet.expanded.insert(focus) }
            let models = controller.models
            sheet.notices = await Task.detached(priority: .userInitiated) {
                var texts: [String: String] = [:]
                for model in models { texts[model.id] = ModelInventory.noticeText(for: model) }
                return texts
            }.value
            sheet.loaded = true
        }
    }

    private var filtered: [ModelDescriptor] {
        let query = sheet.search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return controller.models }
        return controller.models.filter { model in
            [model.displayName, model.license?.spdx ?? "macOS", model.license?.copyright ?? "",
             sheet.notices[model.id] ?? ""].contains { $0.lowercased().contains(query) }
        }
    }

    private func entry(_ model: ModelDescriptor) -> some View {
        let isOpen = Binding {
            sheet.expanded.contains(model.id)
        } set: { open in
            if open { sheet.expanded.insert(model.id) } else { sheet.expanded.remove(model.id) }
        }
        return DisclosureGroup(isExpanded: isOpen) {
            VStack(alignment: .leading, spacing: 6) {
                if let licence = model.license {
                    if !licence.copyright.isEmpty {
                        Text("Copyright © \(licence.copyright)").font(LuttyTheme.secondaryFont)
                    }
                    if let url = URL(string: licence.upstreamURL) {
                        Link(licence.upstreamURL, destination: url).font(LuttyTheme.secondaryFont)
                    }
                }
                if let notice = sheet.notices[model.id] {
                    Text(notice)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                    Button("Copy Notice") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(notice, forType: .string)
                    }
                    .accessibilityLabel("Copy \(model.displayName) notice")
                } else if model.license == nil {
                    Text("Provided by macOS under the macOS licence. Lutty ships no model files for it.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                } else if sheet.loaded {
                    Text("The notice could not be read.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            .padding(.top, 4)
        } label: {
            HStack {
                Text("\(model.displayName) (\(statusLabel(model)))")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                Spacer(minLength: 8)
                Text(model.license?.spdx ?? "macOS API")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    private func statusLabel(_ model: ModelDescriptor) -> String {
        switch model.delivery {
        case .bundled: return "Bundled"
        case .system: return "macOS"
        case .download:
            switch controller.rows[model.id]?.status {
            case .bundled(let version):
                return "Bundled · \(ModelFormat.version(version))"
            case .installed(let version):
                return "Installed · \(ModelFormat.version(version))"
            default:
                return "Not downloaded"
            }
        }
    }
}
