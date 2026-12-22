import AppKit
import LuttyCore
import SwiftUI

/// Settings › On-Device Models: what each on-device model is for, whether it is installed, what it uses on disk, and its
/// licence. Downloads run through `ModelStoreController`, so they also show in the Jobs tray and in any inline
/// prompt for the same model.
struct ModelsSettingsView: View {
    @ObservedObject var controller: ModelStoreController
    var onOpenPrivacy: (() -> Void)? = nil
    var onClearAnalysisCache: (() -> Void)? = nil
    var clearingAnalysisCache: Bool = false

    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var uiState = UIState()

    @MainActor
    private final class UIState: ObservableObject {
        @Published var confirmingClearCache = false
        @Published var confirmingResetPerformance = false
    }

    private static let performanceKeys = [
        "models.computeUnits",
        "models.pauseOnLowPowerMode",
        "models.removeOlderVersionsAfterUpdate",
    ]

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
        let performanceOverrides = settings.overriddenCount(forKeys: Self.performanceKeys)
        let storageChanged = settings.isOverridden("cache.analysis.maxMB")
        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            // section-inventory: header. The privacy note introduces the whole Models section and stays visible
            // while its sections are collapsed.
            privacyBanner
            LuttyDisclosure("Storage", id: "settings.models.storage", systemImage: "internaldrive",
                            detail: storageDisclosureDetail(changed: storageChanged), busy: controller.refreshing) {
                storage
            }
            .resetAction(title: "Reset Storage Settings",
                         detail: "Restore the default 4 GB analysis cache limit.",
                         disabled: !storageChanged) {
                _ = try? settings.reset(key: "cache.analysis.maxMB")
            }
            LuttyDisclosure("Performance", id: "settings.models.performance", systemImage: "gauge.with.dots.needle.67percent",
                            detail: performanceDisclosureDetail(overrides: performanceOverrides)) {
                performance
            }
            .resetAction(title: "Reset Performance Settings",
                         detail: "Restore Automatic compute units, Low Power Mode pause, and automatic version cleanup.",
                         disabled: performanceOverrides == 0) {
                if performanceOverrides > 1 {
                    uiState.confirmingResetPerformance = true
                } else {
                    settings.resetModelsPerformance()
                }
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
        .onChange(of: clearingAnalysisCache) { wasClearing, nowClearing in
            if wasClearing && !nowClearing {
                Task { await controller.refreshAnalysisCacheStats() }
            }
        }
        .sheet(item: $controller.acknowledgements) { request in
            AcknowledgementsView(controller: controller, focus: request.modelID)
        }
        .alert("Empty Analysis Cache?", isPresented: $uiState.confirmingClearCache) {
            Button("Cancel", role: .cancel) {}
            Button("Empty Cache", role: .destructive) {
                if let onClearAnalysisCache {
                    onClearAnalysisCache()
                } else {
                    Task {
                        _ = await Task.detached(priority: .utility) {
                            try? AnalysisCache.shared?.clear()
                        }.value
                        await controller.refreshAnalysisCacheStats()
                    }
                }
            }
        } message: {
            Text("Remove cached on-device model analysis results (\(ModelFormat.bytes(controller.analysisCacheBytes)))? "
                 + "Existing edits stay intact, and Lutty will re-analyse files when needed. This can’t be undone.")
        }
        .alert("Reset Performance Settings?", isPresented: $uiState.confirmingResetPerformance) {
            Button("Export First…") {
                LuttySettingsFocusBus.shared.includeSettingsExporter = true
            }
            Button("Reset Performance", role: .destructive) {
                settings.resetModelsPerformance()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reset \(performanceOverrides) overridden settings in Performance to defaults? This can’t be undone.")
        }
    }

    private func storageDisclosureDetail(changed: Bool) -> String {
        let base = ModelFormat.bytes(controller.totalInstalledBytes + controller.analysisCacheBytes)
        return changed ? "\(base) · 1 changed" : base
    }

    private func performanceDisclosureDetail(overrides: Int) -> String {
        let label = computeUnitChoices.first { $0.id == settings.modelsComputeUnits }?.title ?? "Automatic"
        return overrides > 0 ? "\(label) · \(overrides) changed" : label
    }

    private var privacyBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            LuttyRowNote("On-device models use the network only to download.")
            Spacer(minLength: 4)
            if let onOpenPrivacy {
                Button("Privacy →", action: onOpenPrivacy)
                    .buttonStyle(LuttyLinkButtonStyle())
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Value stored in `cache.analysis.maxMB` for the "No limit" option (`0` = unbounded in `AnalysisCache` & `SettingsRegistry`).
    private var analysisCacheNoLimitMB: Int { 0 }

    private var analysisCacheChoices: [LuttyChoice<Int>] {
        let noLimit = analysisCacheNoLimitMB
        var values = [1024, 2048, 4096, 8192, noLimit]
        let current = settings.analysisCacheMaxMB
        if !values.contains(current) {
            values.insert(current, at: 0)
        }
        var seen: Set<Int> = []
        return values.filter { seen.insert($0).inserted }.map { mb in
            let title: String
            if mb == noLimit {
                title = "No limit"
            } else if mb >= 1024 && mb % 1024 == 0 {
                title = "\(mb / 1024) GB"
            } else {
                title = "\(mb) MB"
            }
            return LuttyChoice(mb, title)
        }
    }

    private var analysisCacheLimitDisplay: String {
        let current = settings.analysisCacheMaxMB
        if current == analysisCacheNoLimitMB { return "No limit" }
        if current >= 1024 && current % 1024 == 0 { return "\(current / 1024) GB" }
        return "\(current) MB"
    }

    private var combinedStorageSummary: String {
        let modelsText = ModelFormat.bytes(controller.totalInstalledBytes)
        if !controller.analysisCacheAvailable {
            return "Models \(modelsText) · Analysis cache disabled"
        }
        let cacheUsed = ModelFormat.bytes(controller.analysisCacheBytes)
        return "Models \(modelsText) · Analysis cache \(cacheUsed) of \(analysisCacheLimitDisplay)"
    }

    private var storage: some View {
        let remaining = controller.downloadAllBytes
        let candidates = controller.downloadAllCandidates.count
        let emptyCacheDetail: String = if clearingAnalysisCache {
            "Emptying cached on-device model analysis records…"
        } else if !controller.analysisCacheAvailable {
            "Analysis cache is unavailable."
        } else if controller.analysisCacheBytes == 0 {
            "Analysis cache is already empty"
        } else {
            "Delete cached on-device model analysis records to reclaim disk space. Existing edits stay intact."
        }
        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            Text(combinedStorageSummary)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
            LuttySettingPickerRow(
                key: "cache.analysis.maxMB",
                selection: Binding(
                    get: { settings.analysisCacheMaxMB },
                    set: { settings.analysisCacheMaxMB = $0 }
                ),
                choices: analysisCacheChoices,
                title: "Analysis cache limit"
            )
            .accessibilityIdentifier("lutty.settings.models.analysisCacheLimit")
            if controller.isOffline {
                LuttyBanner(
                    severity: .info,
                    message: "Offline — connect to download models. Installed and built-in models work as usual.",
                    systemImage: "wifi.slash",
                    dismissal: .whileTrue("Clears when this Mac is online.")
                )
            }
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttyIconButton(title: candidates == 0 ? "Download All" : "Download All · \(ModelFormat.bytes(remaining))",
                                systemImage: "arrow.down.circle",
                                detail: candidates == 0 ? "Every model this Mac supports is downloaded or downloading."
                                    : "Downloads \(candidates) model\(candidates == 1 ? "" : "s") one at a time, for "
                                    + "offline work. Each shows in Activity.",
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
            LuttyDisclosure(
                "Storage Details",
                id: "settings.models.storageDetails",
                detail: controller.availableVolumeBytes.map { "\(ModelFormat.bytes($0)) free" },
                level: .group
            ) {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    VStack(spacing: 0) {
                        value("Downloaded models", ModelFormat.bytes(controller.totalInstalledBytes))
                        value("Analysis cache", controller.analysisCacheAvailable
                              ? "\(ModelFormat.bytes(controller.analysisCacheBytes)) of \(analysisCacheLimitDisplay)"
                              : "Disabled")
                        if controller.totalPartialBytes > 0 {
                            value("Partial downloads", ModelFormat.bytes(controller.totalPartialBytes))
                        }
                        if controller.totalStagingBytes > 0 {
                            value("Temporary files", ModelFormat.bytes(controller.totalStagingBytes))
                        }
                        value("Available on volume", controller.availableVolumeBytes.map(ModelFormat.bytes) ?? "—")
                    }
                    HStack(spacing: LuttyTheme.rowSpacing) {
                        LuttyIconButton(
                            title: clearingAnalysisCache ? "Emptying Cache…" : "Empty Analysis Cache…",
                            systemImage: "trash",
                            detail: emptyCacheDetail,
                            role: .destructive,
                            showsTitle: true
                        ) {
                            uiState.confirmingClearCache = true
                        }
                        .disabled(clearingAnalysisCache || !controller.analysisCacheAvailable || controller.analysisCacheBytes == 0)
                        .accessibilityIdentifier("lutty.settings.models.emptyAnalysisCache")
                        if clearingAnalysisCache { ProgressView().controlSize(.small) }
                    }
                    HStack(spacing: LuttyTheme.rowSpacing) {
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
                        LuttyRowNote(summary)
                    }
                    LuttyIconButton(title: "Licences & Acknowledgements…", systemImage: "doc.text",
                                    detail: "Every model’s licence, upstream source and full notice.", showsTitle: true) {
                        controller.showAcknowledgements()
                    }
                    .accessibilityIdentifier("lutty.settings.models.licences")
                    LuttyRowNote("Models ≤ 100 MB ship bundled in Lutty. Larger models are fetched from pinned HTTPS URLs and verified by SHA-256.", font: LuttyTheme.captionFont)
                }
            }
        }
    }

    private var computeUnitChoices: [LuttyChoice<String>] {
        if let choices = SettingsRegistry.descriptor(for: "models.computeUnits")?.choices, !choices.isEmpty {
            return choices.map { LuttyChoice($0.value, $0.title) }
        }
        return [
            LuttyChoice("automatic", "Automatic (recommended)"),
            LuttyChoice("cpuAndNeuralEngine", "CPU & Neural Engine"),
            LuttyChoice("cpuAndGPU", "CPU & GPU"),
            LuttyChoice("cpuOnly", "CPU Only"),
        ]
    }

    private var performance: some View {
        let envOverride = ModelComputePreference.environmentOverride()
        let envOverrideRaw = ProcessInfo.processInfo.environment["LUTTY_ML_COMPUTE_UNITS"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(
                key: "models.computeUnits",
                selection: $settings.modelsComputeUnits,
                choices: computeUnitChoices,
                title: "Compute units"
            )
            .accessibilityIdentifier("lutty.settings.models.computeUnits")
            LuttyRowNote("Applies the next time a model loads. Automatic falls back when a model can’t use the Neural Engine.")
            if let envOverride {
                let displayValue = envOverrideRaw.flatMap { $0.isEmpty ? nil : $0 } ?? envOverride.rawValue
                LuttyBanner(
                    severity: .warning,
                    message: "Overridden by environment variable LUTTY_ML_COMPUTE_UNITS=\(displayValue).",
                    dismissal: .whileTrue("Clears when the variable is removed.")
                )
                .accessibilityIdentifier("lutty.settings.models.computeUnitsEnvOverride")
            }
            LuttySettingToggleRow(
                key: "models.pauseOnLowPowerMode",
                isOn: $settings.modelsPauseOnLowPowerMode,
                title: "Pause background analysis on Low Power Mode"
            )
            .accessibilityIdentifier("lutty.settings.models.pauseOnLowPowerMode")
            LuttySettingToggleRow(
                key: "models.removeOlderVersionsAfterUpdate",
                isOn: $settings.modelsRemoveOlderVersionsAfterUpdate,
                title: "Remove older model versions after update"
            )
            .accessibilityIdentifier("lutty.settings.models.removeOlderVersionsAfterUpdate")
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

/// One model in Settings › On-Device Models: name and licence, features, version and size, status, then its action.
private struct ModelSettingsRow: View {
    let model: ModelDescriptor
    @ObservedObject var controller: ModelStoreController
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var rowState = RowModel()

    @MainActor private final class RowModel: ObservableObject {
        @Published var confirmingRemove = false
        @Published var isExpanded = false
    }

    private var confirmingRemove: Bool {
        get { rowState.confirmingRemove }
        nonmutating set { rowState.confirmingRemove = newValue }
    }

    private func compactStatusText(_ state: ModelAvailability) -> (text: String, tint: Color) {
        let sizeSuffix = model.sizeBytes.map { " · \(ModelFormat.bytes($0))" } ?? ""
        switch state {
        case .unknown: return ("Checking…", LuttyTheme.secondary)
        case .ready:
            if controller.hasUpdateAvailable(for: model) {
                return ("Update\(sizeSuffix)", LuttyTheme.accent)
            }
            if controller.isBundled(model.id) {
                return ("Bundled\(sizeSuffix)", LuttyTheme.secondary)
            }
            if case .bundled = model.delivery {
                return ("Bundled\(sizeSuffix)", LuttyTheme.secondary)
            }
            if case .system = model.delivery {
                return ("macOS", LuttyTheme.secondary)
            }
            let installedBytes = controller.rows[model.id]?.installedBytes ?? model.sizeBytes
            return (installedBytes.map { "Installed · \(ModelFormat.bytes($0))" } ?? "Installed", LuttyTheme.success)
        case .missing(let partial):
            return (partial > 0 ? "Partly downloaded" : "Not downloaded\(sizeSuffix)", LuttyTheme.secondary)
        case .needsRepair: return ("Needs repair", LuttyTheme.warning)
        case .unavailable, .unsupported: return ("Unavailable", LuttyTheme.secondary)
        case .offline: return ("Offline", LuttyTheme.secondary)
        case .lowDisk: return ("Low disk space", LuttyTheme.warning)
        case .failed: return ("Failed", LuttyTheme.warning)
        case .active(let activity): return (activity.caption, LuttyTheme.accent)
        }
    }

    var body: some View {
        let state = controller.availability(model.id)
        let summary = compactStatusText(state)
        let hasError: Bool = {
            if case .ready = state, controller.rows[model.id]?.failure != nil { return true }
            if controller.rows[model.id]?.removeError != nil { return true }
            switch state {
            case .needsRepair, .lowDisk, .failed: return true
            default: return false
            }
        }()
        let showsExpanded = rowState.isExpanded || hasError

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Button {
                    luttyWithAnimation(.easeInOut(duration: 0.16)) {
                        rowState.isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.displayName)
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(summary.text)
                                .font(LuttyTheme.captionFont.monospacedDigit())
                                .foregroundStyle(summary.tint)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .rotationEffect(.degrees(showsExpanded ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip(model.displayName, detail: meta)

                if case .active = state {
                    EmptyView()
                } else {
                    compactPrimaryAction(state)
                }
            }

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
            } else if showsExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(meta)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ModelLicenceBadge(spdx: model.license?.spdx ?? "macOS API") {
                            controller.showAcknowledgements(for: model.id)
                        }
                    }
                    status(state)
                    if controller.hasUpdateAvailable(for: model) {
                        updateAvailableBadge
                    }
                    if case .ready = state, let updateFailure = controller.rows[model.id]?.failure {
                        LuttyBanner(
                            severity: .warning,
                            message: ModelStoreController.message(for: updateFailure, model: model),
                            dismissal: .dismiss { controller.dismissFailure(model.id) }
                        )
                    }
                    if let error = controller.rows[model.id]?.removeError {
                        LuttyBanner(severity: .warning, message: error,
                                    dismissal: .dismiss { controller.dismissRemoveError(model.id) })
                    }
                    actions(state)
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.displayName)
    }

    @ViewBuilder
    private func compactPrimaryAction(_ state: ModelAvailability) -> some View {
        if model.downloadPackage != nil && !controller.isBundled(model.id) {
            switch state {
            case .ready:
                if controller.hasUpdateAvailable(for: model) {
                    updateButton
                }
            case .missing(let partial):
                downloadButton(partial > 0 ? "Resume" : "Download")
            case .needsRepair:
                downloadButton("Repair")
            case .failed(_, let partial):
                retryButton(partial > 0 ? "Resume" : "Retry")
            case .lowDisk, .offline:
                retryButton("Retry")
            case .unknown, .unavailable, .unsupported, .active:
                EmptyView()
            }
        }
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
        case .ready: (readyText, "checkmark.circle.fill", LuttyTheme.success)
        case .missing(let partial):
            partial > 0 ? ("Partly downloaded · \(ModelFormat.bytes(partial)). Download resumes.", nil, LuttyTheme.secondary)
                : ("Not downloaded", nil, LuttyTheme.secondary)
        case .needsRepair(let reason): ("Needs repair · \(reason)", "exclamationmark.triangle.fill", LuttyTheme.warning)
        case .unavailable(let reason): (reason, "info.circle", LuttyTheme.secondary)
        case .unsupported(let reason): (reason, "info.circle", LuttyTheme.secondary)
        case .offline:
            (ModelStoreController.message(for: .offline, model: model), "wifi.slash", LuttyTheme.secondary)
        case .lowDisk(let required, let available):
            (ModelStoreController.message(for: .lowDisk(required: required, available: available), model: model),
             "exclamationmark.triangle.fill", LuttyTheme.warning)
        case .failed(let message, _): (message, "exclamationmark.triangle.fill", LuttyTheme.warning)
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

    private var updateAvailableBadge: some View {
        let versionPart = model.version.map { " · \(ModelFormat.version($0))" } ?? ""
        let sizePart = model.sizeBytes.map { " (\(ModelFormat.bytes($0)))" } ?? ""
        return LuttyPill("Update available\(versionPart)\(sizePart)", icon: "arrow.up.circle.fill", tint: LuttyTheme.accent)
    }

    @ViewBuilder
    private func actions(_ state: ModelAvailability) -> some View {
        if model.downloadPackage != nil && !controller.isBundled(model.id) {
            HStack(spacing: 8) {
                switch state {
                case .ready:
                    if controller.hasUpdateAvailable(for: model) {
                        updateButton
                    }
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

    private var updateButton: some View {
        let size = model.sizeBytes.map(ModelFormat.bytes) ?? ""
        return LuttyIconButton(
            title: "Update",
            systemImage: "arrow.up.circle",
            detail: controller.isOffline
                ? "Offline — connect to download the update. The installed version keeps working offline."
                : "Download and install the newer \(model.shortName) version (\(size)). Existing edits stay intact.",
            prominent: true,
            showsTitle: true
        ) {
            controller.updateModel(model.id)
        }
        .disabled(controller.isOffline)
        .accessibilityLabel("Update \(model.displayName)")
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

/// Every model's licence, upstream source and verbatim notice, from Settings › On-Device Models, a licence badge or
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
        LuttySheet(
            title: "Model Licences & Acknowledgements",
            primaryTitle: "Done",
            cancelTitle: "Close",
            width: 540,
            onCancel: { dismiss() },
            onPrimary: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttySearchField("Search notices…", text: $sheet.search)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                            let shown = filtered
                            if shown.isEmpty {
                                LuttyRowNote("No notices match.")
                            }
                            ForEach(shown, id: \.id) { model in
                                entry(model).id(model.id)
                            }
                        }
                    }
                    .frame(height: 320)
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
        }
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
        let open = sheet.expanded.contains(model.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                luttyWithAnimation(.easeInOut(duration: 0.16)) {
                    if open { sheet.expanded.remove(model.id) } else { sheet.expanded.insert(model.id) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text("\(model.displayName) (\(statusLabel(model)))")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(model.license?.spdx ?? "macOS API")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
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
                            .font(LuttyTheme.captionFont.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(LuttyTheme.rowSpacing)
                            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                        LuttyIconButton(
                            title: "Copy Notice",
                            systemImage: "doc.on.doc",
                            detail: "Copy this model's licence notice text to the clipboard.",
                            showsTitle: true
                        ) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(notice, forType: .string)
                        }
                        .accessibilityLabel("Copy \(model.displayName) notice")
                    } else if model.license == nil {
                        LuttyRowNote("Provided by macOS under the macOS licence. Lutty ships no model files for it.")
                    } else if sheet.loaded {
                        LuttyRowNote("The notice could not be read.")
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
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
