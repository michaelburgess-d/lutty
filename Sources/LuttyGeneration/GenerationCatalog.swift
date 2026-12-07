import Foundation
import LuttyCore
import LuttyFoundation

struct CatalogList: Decodable {
    let data: [CatalogModel]
}

struct CatalogModel: Decodable {
    let id: String
    let name: String
    let description: String?
    let canonicalSlug: String?
    let supportedParameters: [String: GenerationParameter]?
    let supportedDurations: [Int]?
    let supportedSizes: [String]?
    let supportedResolutions: [String]?
    let supportedAspectRatios: [String]?
    let supportedFrameImages: [String]?
    let pricingSkus: [String: Money]?
    let generateAudio: Bool?
    let providerTag: String?
    let inputModalities: [GenerationModality]?
    let outputModalities: [GenerationModality]?

    var parameters: [String: GenerationParameter] {
        supportedParameters ?? outputModalities?.first?.supportedParameters ?? [:]
    }

    /// The public video catalog may omit descriptors. Use published bounds only for known models.
    private var veo: Bool {
        ["google/veo-3.1", "google/veo-3.1-fast", "google/veo-3.1-lite"].contains(id)
    }

    var isSeedance: Bool {
        ["bytedance/seedance-2.0", "bytedance/seedance-2.0-fast", "bytedance/seedance-2.0-mini",
         "bytedance/seedance-2.5", "bytedance/seedance-2.5-flash"].contains(id)
    }

    private var seedanceLongClips: Bool { isSeedance && id.contains("2.5") }

    var durations: [Int] {
        supportedDurations ?? parameters["duration"]?.integers ?? (
            isSeedance ? Array(4 ... (seedanceLongClips ? 30 : 15)) : (veo ? [4, 6, 8] : [])
        )
    }

    var resolutions: [String] {
        if let advertised = supportedResolutions ?? parameters["resolution"]?.strings { return advertised }
        if veo { return id.hasSuffix("-lite") ? ["720p", "1080p"] : ["720p", "1080p", "4K"] }
        if isSeedance { return id == "bytedance/seedance-2.0" ? ["480p", "720p", "1080p", "4K"] : ["480p", "720p"] }
        return []
    }

    var aspectRatios: [String] {
        supportedAspectRatios ?? parameters["aspect_ratio"]?.strings ?? (
            isSeedance ? ["16:9", "4:3", "1:1", "3:4", "9:16", "21:9"] : (veo ? ["16:9", "9:16"] : [])
        )
    }

    var audio: Bool { parameters["generate_audio"] != nil || generateAudio != nil || veo || isSeedance }

    var frameImages: [String] {
        supportedFrameImages ?? inputModalities?.first { $0.type == "image" }?
            .supportedInputs?["role"]?.strings ?? (veo || isSeedance ? ["first_frame", "last_frame"] : [])
    }

    var imageFormats: [String] { parameters["output_format"]?.strings ?? [] }

    func display(kind: GenerationKind, imageEndpoints: [ImageEndpoint]? = nil,
                 videoProvider: String? = nil) -> GenerationModel {
        let formatSets = imageEndpoints?.map { $0.parameters["output_format"]?.strings ?? [] }
        let resolutions = imageEndpoints?.map { $0.parameters["resolution"]?.strings ?? [] }
        let ratios = imageEndpoints?.map { $0.parameters["aspect_ratio"]?.strings ?? [] }
        let qualities = imageEndpoints?.map { $0.parameters["quality"]?.strings ?? [] }
        let ref = imageEndpoints?.map(\.maximumReferences).max() ??
            parameters["input_references"]?.max ??
            inputModalities?.first { $0.type == "image" }?.supportedInputs?["references"]?.max ?? 0
        let frameRoles = frameImages.compactMap(GenerationReferenceRole.init(rawValue:))
        let roles: [GenerationReferenceRole] = kind == .video
            ? (isSeedance ? frameRoles + [.reference] : (isVideoEditor ? [.sourceVideo] : frameRoles))
            : (ref > 0 ? [.reference] : [])
        return GenerationModel(
            id: id, name: name, description: description ?? "", kind: kind,
            providers: imageEndpoints.map { Self.unique($0.compactMap(\.providerTag)) } ??
                (videoProvider ?? providerTag).map { [$0] } ?? [],
            resolutions: resolutions.map { Self.unique($0.flatMap { $0 }) } ?? self.resolutions,
            aspectRatios: ratios.map { Self.unique($0.flatMap { $0 }) } ?? aspectRatios,
            durations: durations,
            qualities: qualities.map { Self.unique($0.flatMap { $0 }) } ?? parameters["quality"]?.strings ?? [],
            outputFormats: kind == .video ? ["mp4"] : formatSets.map { Self.unique($0.flatMap { $0 }) } ?? imageFormats,
            referenceRoles: roles,
            maximumReferences: kind == .video ? (isSeedance ? 4 : roles.count) : min(16, ref), supportsAudio: audio,
            defaultAudio: generateAudio ?? (isSeedance ? true : (veo ? false : nil))
        )
    }

    var isVideoEditor: Bool {
        id == "black-forest-labs/flux-video-edit" && inputModalities?.contains { $0.type == "video" } == true
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }
}

struct GenerationParameter: Decodable {
    let choices: [Choice]?
    let min: Int?
    let max: Int?

    enum CodingKeys: String, CodingKey { case choices = "values", min, max }

    var strings: [String]? { choices.map { $0.compactMap(\.text) } }
    var integers: [Int]? { choices.map { $0.compactMap(\.number) } }

    struct Choice: Decodable {
        let text: String?
        let number: Int?
        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            text = try? value.decode(String.self)
            number = try? value.decode(Int.self)
        }
    }
}

struct GenerationModality: Decodable {
    let type: String
    let supportedInputs: [String: GenerationParameter]?
    let supportedParameters: [String: GenerationParameter]?
}

struct ImageEndpointList: Decodable {
    let id: String
    let endpoints: [ImageEndpoint]
}

struct ImageEndpoint: Decodable {
    let providerTag: String?
    let supportedParameters: [String: GenerationParameter]?
    let pricing: [ImagePrice]?
    let inputModalities: [GenerationModality]?
    let outputModalities: [GenerationModality]?

    var parameters: [String: GenerationParameter] { supportedParameters ?? outputModalities?.first?.supportedParameters ?? [:] }
    var referenceRange: GenerationParameter? {
        parameters["input_references"] ?? inputModalities?.first { $0.type == "image" }?.supportedInputs?["references"]
    }
    var maximumReferences: Int { referenceRange?.max ?? 0 }

    func accepts(_ request: GenerationRequest) -> Bool {
        let options = [
            "resolution": request.resolution, "aspect_ratio": request.aspectRatio,
            "quality": request.quality, "output_format": request.outputFormat,
        ]
        let count = request.references?.count ?? 0
        return count >= (referenceRange?.min ?? 0) && count <= maximumReferences &&
            options.allSatisfy { field, value in
                guard let value else { return true }
                return parameters[field]?.strings?.contains(value) == true
            }
    }

    func quote(_ request: GenerationRequest) -> (estimate: Decimal?, cap: Decimal?) {
        guard let pricing, !pricing.isEmpty,
              pricing.contains(where: { $0.billable == "output_image" }) else { return (nil, nil) }
        let referenceCount = request.references?.count ?? 0
        let groups = Dictionary(grouping: pricing, by: { $0.billable })
        var estimates = Decimal.zero
        var caps = Decimal.zero
        var exact = true
        var bounded = true
        for (billable, lines) in groups {
            let quantity: Int
            switch billable {
            case "output_image", "request": quantity = 1
            case "input_text": quantity = request.prompt.utf8.count
            case "input_image", "input_reference": quantity = referenceCount
            default: return (nil, nil)
            }
            if quantity == 0 { continue }
            let chosen = applicableLines(lines, for: request)
            guard !chosen.isEmpty else { return (nil, nil) }
            var costs: [Decimal] = []
            for line in chosen {
                let count: Decimal
                switch (line.unit, billable) {
                case ("request", "output_image"), ("image", "output_image"), ("image", "input_image"), ("image", "input_reference"),
                     ("reference", "input_reference"), ("request", "request"):
                    count = Decimal(quantity)
                case ("token", "input_text"):
                    // One token per UTF-8 byte plus request framing is deliberately conservative.
                    count = Decimal(quantity + 128)
                case ("megapixel", "output_image"):
                    guard let pixels = maximumOutputPixels(parameters["size"]?.strings) else { return (nil, nil) }
                    count = Decimal((pixels + 999_999) / 1_000_000)
                    exact = false
                case ("token", "output_image"), ("token", "input_image"), ("token", "input_reference"):
                    guard line.costUsd.value == 0 else {
                        // Do not promote token estimates without a published upper token count.
                        bounded = false
                        continue
                    }
                    count = 0
                default: return (nil, nil)
                }
                costs.append(line.costUsd.value * count)
            }
            if let maximum = costs.max() {
                caps += maximum
                estimates += maximum
                if costs.min() != maximum { exact = false }
            }
        }
        guard bounded else { return (nil, nil) }
        return (exact ? estimates : nil, caps)
    }

    private func applicableLines(_ lines: [ImagePrice], for request: GenerationRequest) -> [ImagePrice] {
        let axes = [("quality", request.quality), ("resolution", request.resolution)]
        let excluded = Set(axes.flatMap { field, selected -> [String] in
            guard let selected else { return [] }
            return (parameters[field]?.strings ?? []).map { $0.lowercased() }.filter { $0 != selected.lowercased() }
        })
        return lines.filter { line in
            let parts = line.variant?.lowercased().split(separator: "_").map(String.init) ?? []
            return excluded.isDisjoint(with: parts)
        }
    }
}

// Named resolution tiers can cover different pixel counts at different aspect ratios.
private func maximumOutputPixels(_ dimensions: [String]?) -> Int? {
    guard let dimensions, !dimensions.isEmpty else { return nil }
    var largest = 0
    for dimension in dimensions {
        let sides = dimension.lowercased().split(separator: "x", omittingEmptySubsequences: false)
        guard sides.count == 2, let width = Int(sides[0]), let height = Int(sides[1]),
              (1...65536).contains(width), (1...65536).contains(height) else { return nil }
        largest = max(largest, width * height)
    }
    return largest
}

struct ImagePrice: Decodable {
    let billable: String
    let unit: String
    let costUsd: Money
    let variant: String?
}

struct Money: Decodable {
    let value: Decimal
    init(from decoder: any Decoder) throws {
        let data = try decoder.singleValueContainer()
        let decimal: Decimal?
        if let text = try? data.decode(String.self) {
            decimal = try? JSONDecoder().decode(Decimal.self, from: Data(text.utf8))
        } else {
            decimal = try? data.decode(Decimal.self)
        }
        guard let decimal, decimal.isFinite, decimal >= 0, decimal <= 100_000 else {
            throw DecodingError.dataCorruptedError(in: data, debugDescription: "Invalid cost.")
        }
        value = decimal
    }
}

struct GenericEndpointList: Decodable {
    let data: Model
    struct Model: Decodable {
        let id: String
        let endpoints: [Endpoint]
    }
    struct Endpoint: Decodable {
        let tag: String?
        let name: String?
    }
}

extension CatalogModel {
    func videoPrice(_ request: GenerationRequest) -> (estimate: Decimal?, cap: Decimal?) {
        guard let prices = pricingSkus, !prices.isEmpty, let duration = request.duration, duration > 0 else { return (nil, nil) }
        if isSeedance { return seedancePrice(request, prices: prices, duration: duration) }
        var referenceRate = Decimal.zero
        var minimum = Decimal.zero
        var rates: [(key: String, amount: Decimal)] = []
        for (key, price) in prices where price.value != 0 {
            let rate = price.value
            if key.hasPrefix("duration_seconds") {
                rates.append((key, rate))
            } else if key.hasPrefix("cents_per_video_output_second") || key.hasPrefix("cents_per_second_output") {
                rates.append((key, rate / 100))
            } else if ["reference_images", "reference_input_images"].contains(key) {
                referenceRate += rate
            } else if key == "cents_per_image_input" {
                referenceRate += rate / 100
            } else if key == "minimum_cents_per_generation" {
                minimum = rate / 100
            } else {
                // Unknown pricing axes are not assumed to be free.
                return (nil, nil)
            }
        }
        if rates.isEmpty, prices.values.allSatisfy({ $0.value == 0 }) { return (0, 0) }
        guard !rates.isEmpty else { return (nil, nil) }
        let selectedResolution = request.resolution?.lowercased()
        let resolutionSuffixes = ["360p", "480p", "720p", "768p", "1080p", "1k", "2k", "4k"]
        let audioRates = rates.filter {
            if $0.key.contains("_without_audio"), request.generateAudio == true { return false }
            if $0.key.contains("_with_audio"), request.generateAudio == false { return false }
            return true
        }
        let selected = audioRates.filter { row in
            let tier = resolutionSuffixes.first { row.key.hasSuffix("_" + $0) }
            return tier == nil || tier == selectedResolution || selectedResolution == nil
        }
        // Include a base line alongside a resolution-specific line as a hedge against provider defaults.
        guard let maxRate = selected.map(\.amount).max() else { return (nil, nil) }
        let references = Decimal(request.references?.count ?? 0) * referenceRate
        let total = max(minimum, maxRate * Decimal(duration) + references)
        let specific = selected.first {
            guard let selectedResolution else { return false }
            return $0.key.hasSuffix("_" + selectedResolution)
        }
        let estimate = specific.map { max(minimum, $0.amount * Decimal(duration) + references) } ??
            (selected.count == 1 ? total : nil)
        return (estimate, total)
    }

    private func seedancePrice(_ request: GenerationRequest, prices: [String: Money],
                               duration: Int) -> (estimate: Decimal?, cap: Decimal?) {
        // OpenRouter publishes pixels × 24 fps × seconds ÷ 1024 for Seedance video tokens.
        // https://openrouter.ai/bytedance/seedance-2.0
        // BytePlus publishes the output dimensions for each resolution and aspect ratio.
        // https://docs.byteplus.com/en/docs/modelark/video-generation-tutorial
        let pixels: [String: [String: Int]] = [
            "480p": ["wide": seedanceLongClips ? 854 * 480 : 864 * 496, "classic": 752 * 560,
                     "square": 640 * 640, "ultrawide": 992 * 432],
            "720p": ["wide": 1280 * 720, "classic": 1112 * 834, "square": 960 * 960, "ultrawide": 1470 * 630],
            "1080p": ["wide": 1920 * 1080, "classic": 1664 * 1248, "square": 1440 * 1440, "ultrawide": 2206 * 946],
            "4k": ["wide": 3840 * 2160, "classic": 3326 * 2494, "square": 2880 * 2880, "ultrawide": 4398 * 1886],
        ]
        let ratios = ["16:9": "wide", "9:16": "wide", "4:3": "classic", "3:4": "classic",
                      "1:1": "square", "21:9": "ultrawide"]
        guard prices.keys.allSatisfy({ $0.hasPrefix("video_tokens") }),
              let resolution = request.resolution?.lowercased(), let tier = pixels[resolution] else { return (nil, nil) }
        let rates = prices.filter { key, _ in
            if key.hasSuffix("_with_video_input") { return false }
            if key.hasSuffix("_without_audio"), request.generateAudio == true { return false }
            return !pixels.keys.contains { tier in tier != resolution && key.hasSuffix("_" + tier) }
        }
        guard let maximum = rates.values.map(\.value).max() else { return (nil, nil) }
        let specific = rates["video_tokens_" + resolution]?.value ??
            (request.generateAudio == false ? rates["video_tokens_without_audio"]?.value : nil) ?? rates["video_tokens"]?.value

        func tokens(_ pixels: Int) -> Decimal {
            var raw = Decimal(pixels) * Decimal(duration) * 24 / 1024
            var rounded = Decimal.zero
            NSDecimalRound(&rounded, &raw, 0, .up)
            return rounded
        }

        let chosenPixels = request.aspectRatio.flatMap { ratios[$0] }.flatMap { tier[$0] }
        let estimate = chosenPixels.flatMap { count in specific.map { $0 * tokens(count) } }
        let dimensions = supportedSizes ?? parameters["size"]?.strings
        let catalogMaximum = maximumOutputPixels(dimensions)
        guard dimensions == nil || catalogMaximum != nil else { return (estimate, nil) }
        guard chosenPixels != nil || catalogMaximum != nil else { return (estimate, nil) }
        let largest = max(tier.values.max() ?? 0, catalogMaximum ?? 0)
        return (estimate, maximum * tokens(largest))
    }
}
