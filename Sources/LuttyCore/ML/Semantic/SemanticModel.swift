import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// On-device OpenCLIP ViT-B/32 image and text embedding model (Plan 50 Stage 3 Core).
///
/// Completely inert when model artifacts are absent: performs zero network activity, never downloads
/// weights, and discovers Core ML packages + CLIP BPE tokenizer assets solely inside the explicitly
/// injected `modelDirectory`.
///
/// ### Expected directory layout (`modelDirectory`)
/// - Image encoder: `clip-vit-b32-image.mlpackage` (or pre-compiled `.mlmodelc`, or explicit override
///   such as `clip-vit-b32-image-palettized.mlpackage`)
/// - Text encoder: `clip-vit-b32-text.mlpackage` (or pre-compiled `.mlmodelc`, or explicit override)
/// - Tokenizer vocabulary: `vocab.json`
/// - Tokenizer merges: `merges.txt`
///
/// ### Image preprocessing
/// Converted Core ML vision encoders declare an `ImageType` input with scalar `1 / 255` scaling and
/// fuse exact CLIP per-channel `(x - mean) / std` normalization inside the graph. `embed(image:)`
/// draws the input `CGImage` into a 224×224 `32BGRA` `CVPixelBuffer` in sRGB using **center-crop-to-fill**
/// (aspect-fill: scales the shorter edge to the target dimension and center-crops the longer edge,
/// matching CLIP's `Resize(224) + CenterCrop(224)` preprocessing without distortion or letterboxing).
public actor SemanticModel {
    /// Output embedding vector dimensionality for OpenCLIP ViT-B/32.
    public static let embeddingDimension: Int = 512

    /// Default embedding-space identifier used for index and style-history compatibility checks.
    public static let modelSpaceID: String = "openclip-vit-b32@spike"

    /// Default logical model identifier.
    public static let defaultModelID: String = "openclip-vit-b32"

    /// Default model version tag (pre-approval spike space).
    public static let defaultModelVersion: String = "spike"

    /// Default vision encoder bundle filename inside `modelDirectory`.
    public static let defaultImageModelName: String = "clip-vit-b32-image.mlpackage"

    /// Default text encoder bundle filename inside `modelDirectory`.
    public static let defaultTextModelName: String = "clip-vit-b32-text.mlpackage"

    /// Default CLIP BPE vocabulary filename inside `modelDirectory`.
    public static let defaultVocabFileName: String = "vocab.json"

    /// Default CLIP BPE merges filename inside `modelDirectory`.
    public static let defaultMergesFileName: String = "merges.txt"

    /// Default idle unload timeout in seconds (frees ~200–300 MB RAM after inactivity).
    public static let defaultIdleUnloadSeconds: TimeInterval = 120

    /// Expected square input side length for OpenCLIP ViT-B/32 vision models.
    public static let inputImageSize: Int = 224

    /// Explicit filenames for the four artifacts expected inside `modelDirectory`.
    public struct ArtifactNames: Hashable, Sendable {
        public let imageModel: String
        public let textModel: String
        public let vocab: String
        public let merges: String

        public init(
            imageModel: String = SemanticModel.defaultImageModelName,
            textModel: String = SemanticModel.defaultTextModelName,
            vocab: String = SemanticModel.defaultVocabFileName,
            merges: String = SemanticModel.defaultMergesFileName
        ) {
            self.imageModel = imageModel
            self.textModel = textModel
            self.vocab = vocab
            self.merges = merges
        }
    }

    public nonisolated let modelDirectory: URL
    public nonisolated let artifacts: ArtifactNames
    public nonisolated let computeUnits: MLComputeUnits
    public nonisolated let idleUnloadSeconds: TimeInterval
    public nonisolated let modelID: String
    public nonisolated let modelVersion: String

    /// Embedding-space identifier combining `modelID` and `modelVersion` (defaults to `modelSpaceID`).
    public nonisolated var spaceID: String {
        "\(modelID)@\(modelVersion)"
    }

    private enum ResolvedModelArtifact: Sendable {
        case compiled(URL)
        case package(URL)
    }

    private struct ResolvedArtifacts: Sendable {
        let imageModel: ResolvedModelArtifact
        let textModel: ResolvedModelArtifact
        let vocabURL: URL
        let mergesURL: URL
    }

    /// Core ML `MLModel` is documented thread-safe for concurrent predictions.
    private struct SendableMLModel: @unchecked Sendable {
        let raw: MLModel
    }

    private struct LoadedImageModel: Sendable {
        let model: SendableMLModel
        let inputName: String
        let inputWidth: Int
        let inputHeight: Int
        let outputName: String

        nonisolated func predict(image: CGImage) async throws -> [Float] {
            let pixelBuffer = try SemanticModel.makeCenterCroppedPixelBuffer(
                from: image,
                width: inputWidth,
                height: inputHeight
            )
            try Task.checkCancellation()
            let inputProvider = try MLDictionaryFeatureProvider(dictionary: [
                inputName: MLFeatureValue(pixelBuffer: pixelBuffer),
            ])
            let output = try await model.raw.prediction(from: inputProvider)
            try Task.checkCancellation()
            return try SemanticModel.extractNormalizedEmbedding(
                from: output,
                outputName: outputName,
                role: "image"
            )
        }
    }

    private struct LoadedTextModel: Sendable {
        let model: SendableMLModel
        let inputName: String
        let inputShape: [Int]
        let outputName: String

        nonisolated func predict(tokens: [Int32]) async throws -> [Float] {
            let inputArray = try SemanticModel.makeTokenInputArray(tokens: tokens, shape: inputShape)
            let inputProvider = try MLDictionaryFeatureProvider(dictionary: [
                inputName: MLFeatureValue(multiArray: inputArray),
            ])
            let output = try await model.raw.prediction(from: inputProvider)
            try Task.checkCancellation()
            return try SemanticModel.extractNormalizedEmbedding(
                from: output,
                outputName: outputName,
                role: "text"
            )
        }
    }

    private var imageModel: LoadedImageModel?
    private var textModel: LoadedTextModel?
    private var tokenizer: CLIPTokenizer?

    private var compiledImageModelURL: URL?
    private var ownsCompiledImageModel = false
    private var compiledTextModelURL: URL?
    private var ownsCompiledTextModel = false

    private var idleUnloadTask: Task<Void, Never>?

    public init(
        modelDirectory: URL,
        imageModelName: String = defaultImageModelName,
        textModelName: String = defaultTextModelName,
        vocabFileName: String = defaultVocabFileName,
        mergesFileName: String = defaultMergesFileName,
        computeUnits: MLComputeUnits = .all,
        idleUnloadSeconds: TimeInterval = defaultIdleUnloadSeconds,
        modelID: String = defaultModelID,
        modelVersion: String = defaultModelVersion
    ) {
        self.modelDirectory = modelDirectory.standardizedFileURL
        self.artifacts = ArtifactNames(
            imageModel: imageModelName,
            textModel: textModelName,
            vocab: vocabFileName,
            merges: mergesFileName
        )
        self.computeUnits = computeUnits
        self.idleUnloadSeconds = max(0, idleUnloadSeconds)
        self.modelID = modelID
        self.modelVersion = modelVersion
    }

    public init(
        modelDirectory: URL,
        artifacts: ArtifactNames,
        computeUnits: MLComputeUnits = .all,
        idleUnloadSeconds: TimeInterval = defaultIdleUnloadSeconds,
        modelID: String = defaultModelID,
        modelVersion: String = defaultModelVersion
    ) {
        self.modelDirectory = modelDirectory.standardizedFileURL
        self.artifacts = artifacts
        self.computeUnits = computeUnits
        self.idleUnloadSeconds = max(0, idleUnloadSeconds)
        self.modelID = modelID
        self.modelVersion = modelVersion
    }

    deinit {
        idleUnloadTask?.cancel()
        if ownsCompiledImageModel, let url = compiledImageModelURL {
            try? FileManager.default.removeItem(at: url)
        }
        if ownsCompiledTextModel, let url = compiledTextModelURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Availability (Pure Filesystem Check)

    /// Returns `true` iff all four required artifacts (image model, text model, `vocab.json`,
    /// `merges.txt`) exist and are readable in `directory`. Performs no model compilation or loading.
    public static func isAvailable(
        in directory: URL,
        imageModelName: String = defaultImageModelName,
        textModelName: String = defaultTextModelName,
        vocabFileName: String = defaultVocabFileName,
        mergesFileName: String = defaultMergesFileName
    ) -> Bool {
        isAvailable(
            in: directory,
            artifacts: ArtifactNames(
                imageModel: imageModelName,
                textModel: textModelName,
                vocab: vocabFileName,
                merges: mergesFileName
            )
        )
    }

    /// Returns `true` iff all four required artifacts exist and are readable in `directory`.
    public static func isAvailable(in directory: URL, artifacts: ArtifactNames) -> Bool {
        (try? resolveArtifacts(in: directory, artifacts: artifacts)) != nil
    }

    /// Pure filesystem availability check for this model instance's configured directory and artifacts.
    public nonisolated var isAvailable: Bool {
        Self.isAvailable(in: modelDirectory, artifacts: artifacts)
    }

    /// Validates that all four model artifacts are present and readable, throwing `LuttyError.message`
    /// describing the missing artifact otherwise. Performs no model compilation or loading.
    public nonisolated func validateAvailability() throws {
        _ = try Self.resolveArtifacts(in: modelDirectory, artifacts: artifacts)
    }

    /// Returns `true` if either Core ML encoder or tokenizer is currently loaded in memory.
    public var isLoaded: Bool {
        imageModel != nil || textModel != nil || tokenizer != nil
    }

    // MARK: - Embedding API

    /// Embeds `image` into a 512-dimensional L2-normalized `[Float]` vector.
    ///
    /// Lazily compiles and loads the vision encoder on first call, center-crop-to-fills `image` into
    /// a 224×224 `32BGRA` sRGB `CVPixelBuffer`, runs Core ML prediction, validates output shape,
    /// L2-normalizes via `SemanticRanking.l2Normalize`, and resets the idle unload timer.
    public func embed(image: CGImage) async throws -> [Float] {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else {
            throw LuttyError.message("Semantic image embedding failed: input image has zero dimensions.")
        }

        let loaded = try await loadImageModelIfNeeded()
        try Task.checkCancellation()
        resetIdleUnloadTimer()

        let vector = try await loaded.predict(image: image)
        try Task.checkCancellation()
        resetIdleUnloadTimer()

        return vector
    }

    /// Embeds `text` into a 512-dimensional L2-normalized `[Float]` vector.
    ///
    /// Lazily loads `CLIPTokenizer` and compiles/loads the text encoder on first call, encodes `text`
    /// to an `Int32` `(1, 77)` `MLMultiArray`, runs Core ML prediction, validates output shape,
    /// L2-normalizes via `SemanticRanking.l2Normalize`, and resets the idle unload timer.
    public func embed(text: String) async throws -> [Float] {
        try Task.checkCancellation()
        let (loaded, tok) = try await loadTextModelIfNeeded()
        try Task.checkCancellation()
        resetIdleUnloadTimer()

        let tokens = tok.encode(text)
        let vector = try await loaded.predict(tokens: tokens)
        try Task.checkCancellation()
        resetIdleUnloadTimer()

        return vector
    }

    /// Embeds a search query using Plan 50 query expansion: averages the normalized embeddings of
    /// the raw trimmed query and `"a photo of <query>"`, then L2-normalizes the result.
    ///
    /// For empty or whitespace-only queries, embeds the raw string once without expansion.
    public func embedQuery(_ text: String) async throws -> [Float] {
        try Task.checkCancellation()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try await embed(text: text)
        }

        let rawVector = try await embed(text: trimmed)
        try Task.checkCancellation()
        let expandedVector = try await embed(text: "a photo of \(trimmed)")

        guard rawVector.count == Self.embeddingDimension,
              expandedVector.count == Self.embeddingDimension else {
            throw LuttyError.message("Semantic query expansion received unexpected embedding dimension.")
        }

        var averaged = [Float](repeating: 0, count: Self.embeddingDimension)
        for index in 0..<Self.embeddingDimension {
            averaged[index] = 0.5 * (rawVector[index] + expandedVector[index])
        }
        let normalized = SemanticRanking.l2Normalize(averaged)
        guard normalized.contains(where: { $0 != 0 }) else {
            return rawVector
        }
        return normalized
    }

    /// Releases loaded Core ML models and tokenizer from memory while retaining compiled `.mlmodelc`
    /// URLs in memory so subsequent embeds reload without recompiling `.mlpackage` bundles.
    public func unload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        imageModel = nil
        textModel = nil
        tokenizer = nil
    }

    // MARK: - Idle Unload Timer

    private func resetIdleUnloadTimer() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        guard idleUnloadSeconds > 0, idleUnloadSeconds.isFinite else { return }
        let timeout = idleUnloadSeconds
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    // MARK: - Lazy Compilation & Loading

    private func loadImageModelIfNeeded() async throws -> LoadedImageModel {
        if let imageModel {
            return imageModel
        }
        let resolved = try Self.resolveArtifacts(in: modelDirectory, artifacts: artifacts)
        let compiledURL = try await compiledURLForImageModel(resolved.imageModel)
        try Task.checkCancellation()

        let config = makeModelConfiguration()
        let mlModel: MLModel
        do {
            mlModel = try await MLModel.load(contentsOf: compiledURL, configuration: config)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LuttyError.message(
                "Failed to load semantic image model at \(compiledURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        let spec = try Self.inspectImageModelDescription(mlModel.modelDescription)
        let loaded = LoadedImageModel(
            model: SendableMLModel(raw: mlModel),
            inputName: spec.inputName,
            inputWidth: spec.width,
            inputHeight: spec.height,
            outputName: spec.outputName
        )
        self.imageModel = loaded
        return loaded
    }

    private func loadTextModelIfNeeded() async throws -> (LoadedTextModel, CLIPTokenizer) {
        if let textModel, let tokenizer {
            return (textModel, tokenizer)
        }
        let resolved = try Self.resolveArtifacts(in: modelDirectory, artifacts: artifacts)
        try Task.checkCancellation()

        let loadedTokenizer: CLIPTokenizer
        if let existing = self.tokenizer {
            loadedTokenizer = existing
        } else {
            do {
                loadedTokenizer = try CLIPTokenizer(vocabURL: resolved.vocabURL, mergesURL: resolved.mergesURL)
            } catch {
                throw LuttyError.message("Failed to load CLIP tokenizer: \(error.localizedDescription)")
            }
            self.tokenizer = loadedTokenizer
        }

        if let textModel {
            return (textModel, loadedTokenizer)
        }

        let compiledURL = try await compiledURLForTextModel(resolved.textModel)
        try Task.checkCancellation()

        let config = makeModelConfiguration()
        let mlModel: MLModel
        do {
            mlModel = try await MLModel.load(contentsOf: compiledURL, configuration: config)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LuttyError.message(
                "Failed to load semantic text model at \(compiledURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        let spec = try Self.inspectTextModelDescription(mlModel.modelDescription)
        let loaded = LoadedTextModel(
            model: SendableMLModel(raw: mlModel),
            inputName: spec.inputName,
            inputShape: spec.inputShape,
            outputName: spec.outputName
        )
        self.textModel = loaded
        return (loaded, loadedTokenizer)
    }

    private func compiledURLForImageModel(_ artifact: ResolvedModelArtifact) async throws -> URL {
        switch artifact {
        case .compiled(let url):
            return url
        case .package(let packageURL):
            if let cached = compiledImageModelURL, FileManager.default.fileExists(atPath: cached.path) {
                return cached
            }
            let compiled = try await compileModelPackage(packageURL, role: "image")
            if ownsCompiledImageModel, let previous = compiledImageModelURL, previous != compiled {
                try? FileManager.default.removeItem(at: previous)
            }
            compiledImageModelURL = compiled
            ownsCompiledImageModel = true
            return compiled
        }
    }

    private func compiledURLForTextModel(_ artifact: ResolvedModelArtifact) async throws -> URL {
        switch artifact {
        case .compiled(let url):
            return url
        case .package(let packageURL):
            if let cached = compiledTextModelURL, FileManager.default.fileExists(atPath: cached.path) {
                return cached
            }
            let compiled = try await compileModelPackage(packageURL, role: "text")
            if ownsCompiledTextModel, let previous = compiledTextModelURL, previous != compiled {
                try? FileManager.default.removeItem(at: previous)
            }
            compiledTextModelURL = compiled
            ownsCompiledTextModel = true
            return compiled
        }
    }

    private func compileModelPackage(_ packageURL: URL, role: String) async throws -> URL {
        try Task.checkCancellation()
        do {
            return try await MLModel.compileModel(at: packageURL)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LuttyError.message(
                "Failed to compile semantic \(role) model (\(packageURL.lastPathComponent)): \(error.localizedDescription)"
            )
        }
    }

    private nonisolated func makeModelConfiguration() -> MLModelConfiguration {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        return config
    }

    // MARK: - Artifact Resolution

    private static func resolveArtifacts(
        in directory: URL,
        artifacts: ArtifactNames
    ) throws -> ResolvedArtifacts {
        let manager = FileManager.default
        var dirFlag: ObjCBool = false
        guard directory.isFileURL,
              manager.fileExists(atPath: directory.path, isDirectory: &dirFlag),
              dirFlag.boolValue else {
            throw LuttyError.message(
                "Semantic model is unavailable: directory not found at \(directory.path)."
            )
        }

        let imageArtifact = try resolveModelBundle(
            named: artifacts.imageModel,
            in: directory,
            role: "image encoder"
        )
        let textArtifact = try resolveModelBundle(
            named: artifacts.textModel,
            in: directory,
            role: "text encoder"
        )
        let vocabURL = try resolveRegularFile(
            named: artifacts.vocab,
            in: directory,
            role: "tokenizer vocabulary"
        )
        let mergesURL = try resolveRegularFile(
            named: artifacts.merges,
            in: directory,
            role: "tokenizer merges"
        )

        return ResolvedArtifacts(
            imageModel: imageArtifact,
            textModel: textArtifact,
            vocabURL: vocabURL,
            mergesURL: mergesURL
        )
    }

    private static func resolveModelBundle(
        named filename: String,
        in directory: URL,
        role: String
    ) throws -> ResolvedModelArtifact {
        let manager = FileManager.default
        let primary = directory.appendingPathComponent(filename)
        var isDir: ObjCBool = false
        if manager.fileExists(atPath: primary.path, isDirectory: &isDir),
           isDir.boolValue,
           manager.isReadableFile(atPath: primary.path) {
            if primary.pathExtension.lowercased() == "mlmodelc" {
                return .compiled(primary)
            }
            return .package(primary)
        }

        // If a `.mlpackage` name was configured and a pre-compiled sibling `.mlmodelc` exists,
        // load the compiled model directly without needing a compile step.
        if primary.pathExtension.lowercased() == "mlpackage" {
            let compiledSibling = primary.deletingPathExtension().appendingPathExtension("mlmodelc")
            var siblingIsDir: ObjCBool = false
            if manager.fileExists(atPath: compiledSibling.path, isDirectory: &siblingIsDir),
               siblingIsDir.boolValue,
               manager.isReadableFile(atPath: compiledSibling.path) {
                return .compiled(compiledSibling)
            }
        }

        throw LuttyError.message(
            "Semantic model artifact missing: \(role) (\(filename)) not found or unreadable in \(directory.path)."
        )
    }

    private static func resolveRegularFile(
        named filename: String,
        in directory: URL,
        role: String
    ) throws -> URL {
        let manager = FileManager.default
        let url = directory.appendingPathComponent(filename)
        var isDir: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDir),
              !isDir.boolValue,
              manager.isReadableFile(atPath: url.path) else {
            throw LuttyError.message(
                "Semantic model artifact missing: \(role) (\(filename)) not found or unreadable in \(directory.path)."
            )
        }
        return url
    }

    // MARK: - Model Description Inspection

    private struct ImageModelSpec {
        let inputName: String
        let width: Int
        let height: Int
        let outputName: String
    }

    private struct TextModelSpec {
        let inputName: String
        let inputShape: [Int]
        let outputName: String
    }

    private static func inspectImageModelDescription(_ description: MLModelDescription) throws -> ImageModelSpec {
        let imageInput: MLFeatureDescription? = {
            if let preferred = description.inputDescriptionsByName["image"], preferred.type == .image {
                return preferred
            }
            return description.inputDescriptionsByName.keys.sorted()
                .compactMap { description.inputDescriptionsByName[$0] }
                .first { $0.type == .image }
        }()
        guard let imageInput else {
            throw LuttyError.message("Semantic image model declares no image input feature.")
        }

        let constraint = imageInput.imageConstraint
        let width = (constraint?.pixelsWide ?? 0) > 0 ? constraint!.pixelsWide : inputImageSize
        let height = (constraint?.pixelsHigh ?? 0) > 0 ? constraint!.pixelsHigh : inputImageSize
        guard width > 0, height > 0 else {
            throw LuttyError.message("Semantic image model declared invalid image dimensions \(width)×\(height).")
        }

        let outputDesc = try discoverEmbeddingOutput(from: description, role: "image")
        return ImageModelSpec(
            inputName: imageInput.name,
            width: width,
            height: height,
            outputName: outputDesc.name
        )
    }

    private static func inspectTextModelDescription(_ description: MLModelDescription) throws -> TextModelSpec {
        let tokenInput: MLFeatureDescription? = {
            if let preferred = description.inputDescriptionsByName["input_ids"], preferred.type == .multiArray {
                return preferred
            }
            return description.inputDescriptionsByName.keys.sorted()
                .compactMap { description.inputDescriptionsByName[$0] }
                .first { $0.type == .multiArray }
        }()
        guard let tokenInput else {
            throw LuttyError.message("Semantic text model declares no multi-array input feature.")
        }

        let inputShape: [Int]
        if let constraint = tokenInput.multiArrayConstraint {
            if constraint.dataType != .int32 {
                throw LuttyError.message(
                    "Semantic text model input '\(tokenInput.name)' expects unsupported data type \(constraint.dataType.rawValue) (expected Int32)."
                )
            }
            let declared = constraint.shape.map(\.intValue)
            if declared.isEmpty {
                inputShape = [1, CLIPTokenizer.contextLength]
            } else if declared == [1, CLIPTokenizer.contextLength] || declared == [CLIPTokenizer.contextLength] {
                inputShape = declared
            } else {
                throw LuttyError.message(
                    "Semantic text model input '\(tokenInput.name)' has unexpected shape \(declared) (expected [1, \(CLIPTokenizer.contextLength)])."
                )
            }
        } else {
            inputShape = [1, CLIPTokenizer.contextLength]
        }

        let outputDesc = try discoverEmbeddingOutput(from: description, role: "text")
        return TextModelSpec(
            inputName: tokenInput.name,
            inputShape: inputShape,
            outputName: outputDesc.name
        )
    }

    private static func discoverEmbeddingOutput(
        from description: MLModelDescription,
        role: String
    ) throws -> MLFeatureDescription {
        let output: MLFeatureDescription? = {
            if let preferred = description.outputDescriptionsByName["embedding"], preferred.type == .multiArray {
                return preferred
            }
            return description.outputDescriptionsByName.keys.sorted()
                .compactMap { description.outputDescriptionsByName[$0] }
                .first { $0.type == .multiArray }
        }()
        guard let output else {
            throw LuttyError.message("Semantic \(role) model declares no multi-array output feature.")
        }
        if let constraint = output.multiArrayConstraint {
            let declared = constraint.shape.map(\.intValue)
            if !declared.isEmpty {
                let valid = declared == [1, embeddingDimension] || declared == [embeddingDimension]
                guard valid else {
                    throw LuttyError.message(
                        "Semantic \(role) model output '\(output.name)' has unexpected shape \(declared) (expected [1, \(embeddingDimension)])."
                    )
                }
            }
        }
        return output
    }

    // MARK: - Preprocessing & Tensor Extraction

    /// Scales `image` using center-crop-to-fill (aspect-fill) into a `width × height` `32BGRA` sRGB
    /// `CVPixelBuffer`, matching OpenCLIP's `Resize(224) + CenterCrop(224)` framing.
    internal static func makeCenterCroppedPixelBuffer(
        from image: CGImage,
        width: Int,
        height: Int
    ) throws -> CVPixelBuffer {
        guard width > 0, height > 0 else {
            throw LuttyError.message("Invalid semantic pixel buffer dimensions \(width)×\(height).")
        }
        var pixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw LuttyError.message("Could not allocate \(width)×\(height) pixel buffer for semantic image model.")
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            throw LuttyError.message("Semantic image pixel buffer has no base address.")
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: GradeEngine.sRGB,
            bitmapInfo: bitmapInfo
        ) else {
            throw LuttyError.message("Could not create CGContext for semantic image model input.")
        }

        // Composite over opaque black so transparent PNG regions yield deterministic zero RGB values.
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let srcW = Double(image.width)
        let srcH = Double(image.height)
        let dstW = Double(width)
        let dstH = Double(height)
        let scale = max(dstW / srcW, dstH / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        let drawRect = CGRect(
            x: (dstW - drawW) * 0.5,
            y: (dstH - drawH) * 0.5,
            width: drawW,
            height: drawH
        )

        context.interpolationQuality = .high
        context.draw(image, in: drawRect)
        return buffer
    }

    private static func makeTokenInputArray(tokens: [Int32], shape: [Int]) throws -> MLMultiArray {
        guard tokens.count == CLIPTokenizer.contextLength else {
            throw LuttyError.message(
                "CLIP tokenizer returned \(tokens.count) tokens (expected \(CLIPTokenizer.contextLength))."
            )
        }
        let nsShape = shape.map { NSNumber(value: $0) }
        let array = try MLMultiArray(shape: nsShape, dataType: .int32)
        let strides = array.strides.map(\.intValue)
        let tokenStride = shape.count == 1 ? strides[0] : strides[1]
        let pointer = array.dataPointer.assumingMemoryBound(to: Int32.self)
        for index in 0..<tokens.count {
            pointer[index * tokenStride] = tokens[index]
        }
        return array
    }

    private static func extractNormalizedEmbedding(
        from output: MLFeatureProvider,
        outputName: String,
        role: String
    ) throws -> [Float] {
        guard let feature = output.featureValue(for: outputName),
              let array = feature.multiArrayValue else {
            throw LuttyError.message(
                "Semantic \(role) model did not return multi-array output '\(outputName)'."
            )
        }
        let shape = array.shape.map(\.intValue)
        let validShape = shape == [1, embeddingDimension] || shape == [embeddingDimension]
        guard validShape, array.count == embeddingDimension else {
            throw LuttyError.message(
                "Semantic \(role) model output '\(outputName)' has bad shape \(shape) (expected [1, \(embeddingDimension)])."
            )
        }

        let strides = array.strides.map(\.intValue)
        let elemStride = shape.count == 1 ? strides[0] : strides[1]
        var values = [Float](repeating: 0, count: embeddingDimension)

        switch array.dataType {
        case .float16:
            let ptr = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for index in 0..<embeddingDimension {
                let value = Float(ptr[index * elemStride])
                guard value.isFinite else {
                    throw LuttyError.message("Semantic \(role) model output contained non-finite Float16 value.")
                }
                values[index] = value
            }
        case .float32:
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
            for index in 0..<embeddingDimension {
                let value = ptr[index * elemStride]
                guard value.isFinite else {
                    throw LuttyError.message("Semantic \(role) model output contained non-finite Float32 value.")
                }
                values[index] = value
            }
        case .double:
            let ptr = array.dataPointer.assumingMemoryBound(to: Double.self)
            for index in 0..<embeddingDimension {
                let value = Float(ptr[index * elemStride])
                guard value.isFinite else {
                    throw LuttyError.message("Semantic \(role) model output contained non-finite Double value.")
                }
                values[index] = value
            }
        default:
            throw LuttyError.message(
                "Semantic \(role) model output '\(outputName)' has unsupported data type \(array.dataType.rawValue)."
            )
        }

        let normalized = SemanticRanking.l2Normalize(values)
        guard normalized.contains(where: { $0 != 0 }) else {
            throw LuttyError.message("Semantic \(role) model produced a zero-norm embedding.")
        }
        return normalized
    }
}
