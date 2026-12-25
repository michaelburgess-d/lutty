import Foundation
import LuttyCore

extension WorkspaceOperation {
    mutating func changeGrade() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "look import":
            let role = try command.choice(command["role"] ?? "creative", from: ["creative", "input"], label: "role")
            let gamut = try command["gamut"].map {
                try command.choice($0, from: InputProfile.allCases.filter(\.isLog).map(\.cliName), label: "gamut")
            }
            if role == "input", gamut == nil { throw CLIError.usage("Confirm the input gamut with --gamut.") }
            return (try json(state.importLooks(args, role: role, gamut: gamut)), state)
        case "look remove":
            let look = try state.look(args[0])
            state.looks.removeAll { $0.path == look.path }
            for file in state.decisions.keys {
                if state.decisions[file]?.look == look.path { state.decisions[file]?.look = nil }
                if state.decisions[file]?.inputLut == look.path { state.decisions[file]?.inputLut = nil }
                if var layers = state.decisions[file]?.styleLayers {
                    for index in layers.indices where layers[index].styleKey == look.path { layers[index].styleKey = nil }
                    state.decisions[file]?.styleLayers = layers
                }
            }
            return (["removed": look.path], state)
        case "look apply":
            let source = state.decision(try state.item())
            let targets = try state.scope(command["scope"] ?? "current")
            let include = command["include-input"] != nil
            let changes = targets.filter {
                let target = state.decision($0)
                return include && GradeEngine.isVideo(URL(fileURLWithPath: $0)) &&
                    (target.input != source.input || target.inputLut != source.inputLut ||
                        (target.rendering ?? "standard") != (source.rendering ?? "standard"))
            }
            let changedInputs = Set(changes)
            if command["dry-run"] != nil {
                return (["targets": targets, "inputChanges": changes], nil)
            }
            let before = state
            var changedTargets: [String] = []
            var changed = false
            for file in targets {
                let original = state.decision(file)
                var target = original
                target.look = source.look
                target.strength = source.strength
                if let layers = source.styleLayers {
                    let sanitized = PortableEditRecipe.sanitizedStyleLayers(layers, copyingEdits: true)
                    target.styleLayers = sanitized.isEmpty ? nil : sanitized
                } else {
                    target.styleLayers = nil
                }
                target.auto = source.auto
                target.autoBias = source.autoBias
                if changedInputs.contains(file) {
                    target.input = source.input
                    target.inputLut = source.inputLut
                    target.rendering = source.rendering
                }
                if !WorkspaceHistory.decisionsEqual(original, target) {
                    state.decisions[file] = target
                    changedTargets.append(file)
                    changed = true
                }
            }
            if !changedTargets.isEmpty {
                state.spreadLinkedLooks(from: before, changedFiles: changedTargets)
            }
            return (["targets": targets, "inputChanges": changes], changed ? state : nil)
        case "look link":
            let resolved = try state.items(args)
            var seen: Set<String> = []
            let ordered = resolved.filter { seen.insert($0).inserted }
            guard ordered.count >= 2 else {
                throw CLIError.usage("Provide at least two distinct files to link.")
            }
            let urls = ordered.map(WorkspaceState.url)
            let urlToFile = Dictionary(uniqueKeysWithValues: zip(urls, ordered))
            let linkID = UUID()
            let linkChanges = LinkedLooks.linking(urls, grades: { url in
                state.decision(urlToFile[url] ?? url.path).lookGrade()
            }, id: linkID)
            for change in linkChanges {
                let file = urlToFile[change.media] ?? change.media.path
                var updated = state.decision(file)
                updated.applyLookGrade(change.after)
                state.decisions[file] = updated
            }
            let lookName = LinkedLooks.lookName(of: state.decision(ordered[0]).lookGrade(), styleTitle: state.lookTitle(for:))
            return (["id": linkID.uuidString, "look": lookName, "files": ordered], state)
        case "look unlink":
            let resolved = try state.items(args)
            var seen: Set<String> = []
            let ordered = resolved.filter { seen.insert($0).inserted }
            let urls = ordered.map(WorkspaceState.url)
            let urlToFile = Dictionary(uniqueKeysWithValues: zip(urls, ordered))
            let unlinkChanges = LinkedLooks.unlinking(urls) { url in
                state.decision(urlToFile[url] ?? url.path).lookGrade()
            }
            var unlinked: [String] = []
            for change in unlinkChanges {
                let file = urlToFile[change.media] ?? change.media.path
                var updated = state.decision(file)
                updated.applyLookGrade(change.after)
                state.decisions[file] = updated
                unlinked.append(file)
            }
            return (["files": unlinked], unlinked.isEmpty ? nil : state)
        default: break
        }
        let file = try state.item(command["file"])
        let original = state.decision(file)
        var grade = original
        switch id {
        case "grade show": return (try json(grade), nil)
        case "look select":
            grade.look = try state.creative(args[0])
            if let strength = command["strength"] { grade.strength = try parseStrength(strength) }
        case "grade input":
            let name = try command.choice(args[0], from: InputProfile.allCases.map(\.cliName), label: "input")
            let profile = InputProfile(cliName: name) ?? .display
            let source = URL(fileURLWithPath: file)
            guard profile.supported(for: source) == profile else {
                switch profile {
                case .cameraRaw: throw CLIError.usage("Camera RAW scene input requires a Sony RAW (.arw) still.")
                case .hlg, .pq: throw CLIError.usage("\(profile.cliName.uppercased()) input requires a video.")
                default: throw CLIError.usage("Log input requires a video.")
                }
            }
            if let lut = command["lut"] {
                if profile.hdrTransferOverride != nil || profile == .cameraRaw {
                    throw CLIError.usage("An input style applies to log input.")
                }
                let selected = try state.look(lut)
                guard selected.status != "unsupported", selected.role == "input", selected.gamut == name else {
                    throw CLIError.failed("E_LOOK", "Import the input style with the matching gamut first.")
                }
                grade.inputLut = selected.path
            } else { grade.inputLut = nil }
            if let rendering = command["rendering"] {
                guard profile.isSceneReferred else {
                    throw CLIError.usage("Rendering applies to log and camera RAW scene input.")
                }
                grade.rendering = try command.choice(rendering, from: LogRendering.allCases.map(\.rawValue), label: "rendering")
            }
            grade.input = profile.rawValue
        case "grade auto":
            let mode = try command.choice(args[0], from: ["off", "default", "auto", "color", "tone"], label: "Auto mode")
            try await AutoBiasCommands.changeModeWithMetadata(mode, file: file, decision: &grade)
        default: break
        }
        guard !WorkspaceHistory.decisionsEqual(original, grade) else {
            return (try json(original), nil)
        }
        let before = state
        state.decisions[file] = grade
        if id == "look select" {
            state.spreadLinkedLooks(from: before, changedFiles: [file])
        }
        return (try json(grade), state)
    }

    func listLookLinks() -> [[String: Any]] {
        let urls = state.files.map(WorkspaceState.url)
        let urlToFile = Dictionary(uniqueKeysWithValues: zip(urls, state.files))
        let groups = LinkedLooks.groups(in: urls) { url in
            state.decision(urlToFile[url] ?? url.path).lookGrade()
        }
        return groups.map { group in
            let files = group.files.map { urlToFile[$0] ?? $0.path }
            let lead = files.first.map { state.decision($0).lookGrade() } ?? Grade()
            let look = LinkedLooks.lookName(of: lead, styleTitle: state.lookTitle(for:))
            return ["id": group.id.uuidString, "look": look, "files": files]
        }
    }

    /// Sets Style Controls from each file's own pixels, as the Auto button in Styles does. Controls outside
    /// `--controls`, and controls the method does not estimate, keep their values.
    mutating func autoStyleControls() async throws -> (Any, WorkspaceState?) {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let method: StyleAutoMethod
        if let name = command["method"] {
            guard let chosen = StyleAutoMethod(rawValue: name) else {
                throw CLIError.usage("Method must be " + StyleAutoMethod.allCases.map(\.rawValue).joined(separator: ", ") + ".")
            }
            method = chosen
        } else {
            method = .standard
        }
        let controls: Set<StyleAutoControl>
        do { controls = try command["controls"].map(StyleAutoControl.parse) ?? StyleAutoControl.all }
        catch { throw CLIError.usage(error.localizedDescription) }
        let time = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let files: [String]
        if let file = command["file"] { files = [try state.item(file)] }
        else { files = try state.scope(command["scope"] ?? "current") }
        let biasEntries = (try? AutoBiasStore.shared.entries()) ?? []
        let cameras = biasEntries.isEmpty
            ? [:]
            : await AutoBiasCommands.readCameraIdentities(for: files.map { URL(fileURLWithPath: $0) })
        var results: [[String: Any]] = []
        var changed = false
        for file in files {
            let original = state.decision(file)
            var decision = original
            let grade = try decision.grade(library: state.styleURLs)
            let source = URL(fileURLWithPath: file)
            let supportedInput = grade.input.supported(for: source)
            let editedTime = GradeEngine.isVideo(source) ? (time ?? (file == state.current ? state.transport.time : nil)) : nil
            let estimate = try await GradeEngine(context: SharedCIContexts.working).estimateStyleControls(source: source, grade: grade, method: method,
                                                                         editedTime: editedTime)
            let autoBias = try AutoBiasCommands.resolveBias(
                for: source, input: supportedInput, entries: biasEntries, cameras: cameras
            )
            let appliedControls = controls.intersection(estimate.controls)
            let placement = AutoBias.placement(
                saved: autoBias,
                for: grade,
                source: source,
                controls: appliedControls
            )
            let rawPicture = estimate.applying(to: grade.picture, controls: controls, autoBias: nil)
            let picture = estimate.applying(to: grade.picture, controls: controls, autoBias: placement.sliderBias)
            decision.picture = picture == PictureAdjustments() && decision.picture == nil ? nil : picture
            decision.autoBias = placement.itemBias
            if !WorkspaceHistory.decisionsEqual(original, decision) {
                let normaliseOn = grade.autoMode.resolved(for: source, input: supportedInput) != .off
                if !appliedControls.isEmpty {
                    var baseline = decision.autoBiasBaseline ?? rawPicture
                    for control in StyleAutoControl.allCases where appliedControls.contains(control) {
                        baseline[keyPath: control.keyPath] = rawPicture[keyPath: control.keyPath]
                    }
                    decision.autoBiasBaseline = baseline
                    if normaliseOn {
                        if var record = decision.autoBiasSliderRecord {
                            record.remove(controls: appliedControls)
                            decision.autoBiasSliderRecord = record.isEmpty ? nil : record
                        }
                    } else {
                        var record = decision.autoBiasSliderRecord ?? AutoBiasSliderRecord()
                        record.record(controls: appliedControls, withoutBias: rawPicture, withBias: picture)
                        decision.autoBiasSliderRecord = record.isEmpty ? nil : record
                    }
                }
                state.decisions[file] = decision
                changed = true
            }
            results.append(["file": file, "picture": try json(picture), "estimate": try json(estimate),
                            "applied": StyleAutoControl.allCases.filter {
                                controls.contains($0) && estimate.controls.contains($0)
                            }.map(\.rawValue)])
        }
        return (["method": method.rawValue, "files": files, "results": results],
                changed && command["dry-run"] == nil ? state : nil)
    }
}

extension Decision {
    /// Projects the look and link fields onto a `Grade` without decoding LUT files from disk, using
    /// `unresolvedCreativeStyle` to carry the raw look token losslessly through `LinkedLooks`.
    func lookGrade() -> Grade {
        var grade = Grade()
        grade.unresolvedCreativeStyle = look
        grade.strength = strength
        grade.styleLayers = styleLayers ?? []
        grade.lookLink = lookLink
        return grade
    }

    /// Writes back the shared look and `lookLink` from a `Grade` produced by `LinkedLooks`.
    mutating func applyLookGrade(_ grade: Grade) {
        look = grade.unresolvedCreativeStyle
        strength = grade.strength
        styleLayers = grade.styleLayers.isEmpty ? nil : grade.styleLayers
        lookLink = grade.lookLink
    }
}

extension WorkspaceState {
    func lookTitle(for key: String) -> String? {
        if let stock = StockLook(rawValue: key) { return stock.title }
        return looks.first(where: { $0.path == key })?.title
    }

    /// Spreads any shared-look changes between `before` and `self` onto linked neighbours using `LinkedLooks`.
    @discardableResult
    mutating func spreadLinkedLooks(from before: WorkspaceState, changedFiles: [String]) -> [String] {
        var seen: Set<String> = []
        var urlToFile: [URL: String] = [:]
        var changes: [EditHistoryChange] = []
        for file in changedFiles where seen.insert(file).inserted {
            let url = Self.url(file)
            urlToFile[url] = file
            changes.append(EditHistoryChange(
                media: url,
                before: before.decision(file).lookGrade(),
                after: decision(file).lookGrade()
            ))
        }
        guard !changes.isEmpty else { return [] }
        for file in files {
            let url = Self.url(file)
            if urlToFile[url] == nil { urlToFile[url] = file }
        }
        let added = LinkedLooks.propagating(&changes) { id in
            var members: [URL: Grade] = [:]
            for file in files {
                let current = decision(file)
                if current.lookLink == id {
                    members[Self.url(file)] = current.lookGrade()
                }
            }
            return members
        }
        for change in changes {
            let file = urlToFile[change.media] ?? change.media.path
            var updated = decision(file)
            let original = updated
            updated.applyLookGrade(change.after)
            if !WorkspaceHistory.decisionsEqual(original, updated) {
                decisions[file] = updated
            }
        }
        return added.map { urlToFile[$0.media] ?? $0.media.path }
    }

    /// Clears `lookLink` on returning files whose saved shared look differs from members already in the workspace.
    mutating func unlinkStaleReturningLooks(for returning: [String], existing: [String]) {
        let candidates = returning.filter { decision($0).lookLink != nil }
        guard !candidates.isEmpty, !existing.isEmpty else { return }
        let returningURLs = candidates.map(Self.url)
        var urlToFile = Dictionary(zip(returningURLs, candidates), uniquingKeysWith: { first, _ in first })
        for file in existing {
            let url = Self.url(file)
            if urlToFile[url] == nil { urlToFile[url] = file }
        }
        let snapshot = self
        let stale = LinkedLooks.staleReturningLinks(
            in: returningURLs,
            grade: { url in snapshot.decision(urlToFile[url] ?? url.path).lookGrade() },
            existingMembers: { id in
                var members: [URL: Grade] = [:]
                for file in existing {
                    let current = snapshot.decision(file)
                    if current.lookLink == id {
                        members[Self.url(file)] = current.lookGrade()
                    }
                }
                return members
            }
        )
        for url in stale {
            let file = urlToFile[url] ?? url.path
            var updated = decision(file)
            updated.lookLink = nil
            decisions[file] = updated
        }
    }
}
