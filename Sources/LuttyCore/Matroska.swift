import AVFoundation
import CryptoKit
import Darwin
import Foundation
import os

struct FFmpegTools: Sendable {
    struct Discovery {
        let ffmpeg: URL?
        let ffprobe: URL?
    }

    private struct ToolPaths: Sendable {
        var ffmpeg: String?
        var ffprobe: String?
    }

    private static let paths = OSAllocatedUnfairLock(initialState: ToolPaths())

    static let missing = LuttyError.message("MKV requires ffmpeg and ffprobe. Install FFmpeg or set the executable paths in Tools.")
    let ffmpeg: URL
    let ffprobe: URL

    init() throws {
        let tools = Self.discovery
        guard let ffmpeg = tools.ffmpeg, let ffprobe = tools.ffprobe else { throw Self.missing }
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
    }

    static func setPaths(ffmpeg: String?, ffprobe: String?) {
        paths.withLock { $0 = ToolPaths(ffmpeg: ffmpeg, ffprobe: ffprobe) }
    }

    static var discovery: Discovery {
        let overrides = paths.withLock { $0 }
        let environment = ProcessInfo.processInfo.environment
        let store = SettingsStore.shared
        return Discovery(
            ffmpeg: locate("ffmpeg", configured: overrides.ffmpeg ?? environment["LUTTY_FFMPEG"] ?? store.optionalString(for: "tools.ffmpegPath")),
            ffprobe: locate("ffprobe", configured: overrides.ffprobe ?? environment["LUTTY_FFPROBE"] ?? store.optionalString(for: "tools.ffprobePath"))
        )
    }

    private static func locate(_ name: String, configured: String?) -> URL? {
        if let path = configured?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return executable(at: path)
        }
        return ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"]
            .lazy.compactMap { executable(at: $0 + "/" + name) }.first
    }

    private static func executable(at path: String) -> URL? {
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true ? url : nil
    }
}

enum MatroskaMedia {
    private static let cache = MatroskaPreparationCache()
    private static let acceptedPictureCodecs: Set<String> = ["h264", "hevc"]
    private static let copiedAudioCodecs: Set<String> = ["aac", "alac"]
    private static let transcodableAudioCodecs: Set<String> = [
        "ac3", "eac3", "dts", "truehd", "flac", "mp3", "mp2", "opus", "vorbis", "speex", "wavpack",
    ]

    struct Inspection: Decodable, Sendable {
        struct Stream: Decodable, Sendable {
            struct Disposition: Decodable, Sendable {
                var defaultTrack: Int?
                var attachedPicture: Int?

                private enum CodingKeys: String, CodingKey {
                    case defaultTrack = "default"
                    case attachedPicture = "attached_pic"
                }
            }

            struct SideData: Decodable, Sendable {
                var rotation: Int?
            }

            let index: Int
            var codec_name: String?
            var codec_type: String?
            var width: Int?
            var height: Int?
            var channels: Int?
            var color_primaries: String?
            var color_transfer: String?
            var color_space: String?
            var avg_frame_rate: String?
            var r_frame_rate: String?
            var tags: [String: String]?
            var disposition: Disposition?
            var side_data_list: [SideData]?

            var name: String { codec_name ?? "unknown" }

            var fps: Double? {
                for rate in [avg_frame_rate, r_frame_rate].compactMap({ $0 }) {
                    let parts = rate.split(separator: "/")
                    if parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]),
                       denominator > 0, numerator > 0, (numerator / denominator).isFinite {
                        return numerator / denominator
                    }
                }
                return nil
            }

            var track: MediaFormats.Probe.Track {
                let rotation = side_data_list?.compactMap(\.rotation).first ?? Int(tags?["rotate"] ?? "") ?? 0
                let rotated = rotation % 180 != 0
                return .init(index: index, codec: name, language: tags?["language"], channels: channels,
                             width: rotated ? height : width, height: rotated ? width : height,
                             colorPrimaries: color_primaries, colorTransfer: color_transfer, colorMatrix: color_space)
            }
        }

        struct Format: Decodable, Sendable {
            var format_name: String?
            var duration: String?
            var tags: [String: String]?
        }

        struct Chapter: Decodable, Sendable {}

        let streams: [Stream]
        let format: Format
        var chapters: [Chapter]?

        var video: [Stream] { streams.filter { $0.codec_type == "video" && $0.disposition?.attachedPicture != 1 } }
        var audio: [Stream] { streams.filter { $0.codec_type == "audio" } }
        var primary: Stream? { video.first { $0.disposition?.defaultTrack == 1 } ?? video.first }
        var canPrepare: Bool { primary.map { acceptedPictureCodecs.contains($0.name) } ?? false }
        var acceptedAudio: [Stream] {
            audio.filter {
                copiedAudioCodecs.contains($0.name) || transcodableAudioCodecs.contains($0.name)
                    || $0.name.hasPrefix("pcm_")
            }
        }

        var warnings: [String] {
            var result: [String] = []
            if video.count > 1 { result.append("MKV preparation uses only the primary video track.") }
            if streams.contains(where: { $0.codec_type == "attachment" || $0.disposition?.attachedPicture == 1 }) {
                result.append("MKV attachments are omitted.")
            }
            if streams.contains(where: { $0.codec_type == "subtitle" }) { result.append("MKV subtitle tracks are omitted.") }
            if streams.contains(where: { $0.codec_type == "data" }) { result.append("MKV data tracks are omitted.") }
            if chapters?.isEmpty == false { result.append("MKV chapters are omitted.") }
            let kept = Set(acceptedAudio.map(\.index))
            let excludedAudio = audio.filter { !kept.contains($0.index) }
            if !excludedAudio.isEmpty {
                let codecs = excludedAudio.map(\.name).joined(separator: ", ")
                result.append("Unsupported MKV audio tracks are omitted (\(codecs)).")
            }
            if acceptedAudio.contains(where: { !copiedAudioCodecs.contains($0.name) }) {
                result.append("MKV audio that cannot be copied to MOV is converted to AAC.")
            }
            return result
        }

        func probe(backendAvailable: Bool) -> MediaFormats.Probe {
            let track = primary?.track
            var notices = warnings
            if !canPrepare { notices.append("The primary video track needs to be H.264 or HEVC.") }
            if !backendAvailable { notices.append("Install ffmpeg to prepare this clip for playback.") }
            return .init(container: "mkv", duration: format.duration.flatMap(Double.init), fps: primary?.fps, width: track?.width,
                         height: track?.height, colorSpace: track?.colorPrimaries, hasAlpha: nil,
                         decoderAvailable: canPrepare && backendAvailable, backend: "ffmpeg",
                         videoTracks: video.map(\.track), audioTracks: audio.map(\.track), warnings: notices)
        }
    }

    static func inspect(_ source: URL, ffprobe: URL) async throws -> Inspection {
        let source = try localFile(source)
        let entries = [
            "format=format_name,duration", "format_tags",
            "stream=index,codec_type,codec_name,width,height,channels,color_space,color_transfer,color_primaries,avg_frame_rate,r_frame_rate",
            "stream_tags=language,rotate", "stream_disposition=default,attached_pic", "stream_side_data=rotation",
            "chapter=id",
        ].joined(separator: ":")
        let data = try await FFmpegCall.run(ffprobe, arguments: [
            "-v", "error", "-protocol_whitelist", "file", "-format_whitelist", "matroska,webm",
            "-show_entries", entries, "-of", "json", "-i", source.path,
        ], title: "inspect the MKV file")
        guard let inspection = try? JSONDecoder().decode(Inspection.self, from: data),
              inspection.format.format_name?.split(separator: ",").contains("matroska") == true else {
            throw LuttyError.message("Could not read the MKV stream details.")
        }
        return inspection
    }

    static func prepare(_ source: URL, tools: FFmpegTools,
                        diskCache isolatedCache: MatroskaDiskCache? = nil) async throws -> MediaFormats.PreparedVideo {
        let canonical = try localFile(source)
        let identity = try cacheKey(canonical, tools: tools)
        let diskCache: MatroskaDiskCache
        if let isolatedCache {
            diskCache = isolatedCache
        } else {
            let directory = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
                .appending(path: "com.michaelburgess-d.lutty/matroska")
            diskCache = MatroskaDiskCache(directory: directory, byteLimit: MatroskaDiskCache.configuredByteLimit)
        }
        let directory = diskCache.directory
        let preparationCache = isolatedCache == nil ? cache : MatroskaPreparationCache()
        return try await preparationCache.value(for: identity, onHit: {
            diskCache.lease(key: identity, source: canonical)
        }) {
            let inspection = try await inspect(canonical, ffprobe: tools.ffprobe)
            guard inspection.canPrepare, let video = inspection.primary else {
                throw LuttyError.message("The primary MKV video track needs to be H.264 or HEVC.")
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let output = diskCache.outputURL(for: identity)
            if let lease = diskCache.lease(key: identity, source: canonical) {
                return .init(url: output, warnings: inspection.warnings, lease: lease)
            }
            let working = directory.appending(path: UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: working) }

            var arguments = [
                "-v", "error", "-nostdin", "-n", "-protocol_whitelist", "file", "-format_whitelist", "matroska,webm",
                "-i", canonical.path, "-map", "0:\(video.index)", "-c:v", "copy",
                "-map_metadata", "-1", "-map_chapters", "-1",
            ]
            let tags = inspection.format.tags ?? [:]
            if let date = metadataValue(tags, keys: ["creation_time", "date_recorded", "date"]) {
                arguments += ["-metadata", "creation_time=" + date]
            }
            if let location = metadataValue(tags, keys: ["location", "location-eng"]) {
                arguments += ["-metadata", "location=" + location]
            }
            let audio = inspection.acceptedAudio
            for (outputIndex, track) in audio.enumerated() {
                let copy = copiedAudioCodecs.contains(track.name)
                arguments += ["-map", "0:\(track.index)", "-c:a:\(outputIndex)", copy ? "copy" : "aac"]
                if !copy { arguments += ["-b:a:\(outputIndex)", "192k"] }
                if let language = languageTag(from: track.tags) {
                    arguments += ["-metadata:s:a:\(outputIndex)", "language=" + language]
                }
            }
            // hvc1 also makes Apple playback accept HEVC streams coming from a Matroska remux.
            if video.name == "hevc" { arguments += ["-tag:v", "hvc1"] }
            arguments += ["-f", "mov", working.path]
            _ = try await FFmpegCall.run(tools.ffmpeg, arguments: arguments, title: "prepare the MKV clip")
            let asset = AVURLAsset(url: working)
            let (duration, playable) = try await asset.load(.duration, .isPlayable)
            let loadedVideo = try await asset.loadTracks(withMediaType: .video)
            let loadedAudio = try await asset.loadTracks(withMediaType: .audio)
            guard playable, duration.isNumeric, duration.seconds > 0,
                  loadedVideo.count == 1, loadedAudio.count == audio.count,
                  try await loadedVideo[0].load(.isDecodable) else {
                throw LuttyError.message("AVFoundation cannot play the prepared MKV track configuration.")
            }
            try Task.checkCancellation()
            guard try cacheKey(canonical, tools: tools) == identity else {
                throw LuttyError.message("The MKV source changed during preparation. Reopen the updated clip.")
            }
            let lease = try diskCache.install(working, key: identity, source: canonical)
            return .init(url: output, warnings: inspection.warnings, lease: lease)
        }
    }

    static func remux(_ source: URL, to destination: URL, plan: ProductionExport.Plan,
                      audioTracks: Int, includeLocation: Bool, tools: FFmpegTools,
                      didWrite: () throws -> Void) async throws {
        let videoCodec = plan.codec == "h264" ? "h264" : "hevc"
        let source = try localFile(source)
        let base = [
            "-v", "error", "-nostdin", "-n", "-protocol_whitelist", "file", "-format_whitelist", "mov,mp4,m4a,3gp,3g2,mj2",
            "-i", source.path, "-map", "0:v:0", "-map", "0:a?", "-map_metadata", "0", "-map_chapters", "-1", "-c", "copy",
        ]
        let location = includeLocation ? [] : [
            "-metadata", "location=", "-metadata", "location-eng=", "-metadata", "com.apple.quicktime.location.ISO6709=",
        ]
        _ = try await FFmpegCall.run(tools.ffmpeg, arguments: base + location + ["-f", "matroska", destination.path],
                                    title: "package the encoded tracks into MKV")
        try didWrite()
        let result = try await inspect(destination, ffprobe: tools.ffprobe)
        guard result.video.count == 1, result.primary?.name == videoCodec,
              result.audio.count == audioTracks, result.audio.allSatisfy({ $0.name == "aac" }),
              let duration = result.format.duration.flatMap(Double.init), duration.isFinite, duration > 0 else {
            throw LuttyError.message("The MKV output did not contain the expected video and audio tracks.")
        }
    }

    private static func localFile(_ source: URL) throws -> URL {
        guard source.isFileURL else { throw LuttyError.message("Choose a local MKV file.") }
        let resolved = source.standardizedFileURL.resolvingSymlinksInPath()
        let attributes = try resolved.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
        guard attributes.isRegularFile == true, attributes.isReadable == true else {
            throw LuttyError.message("The selected media must be a readable local file.")
        }
        return resolved
    }

    private static func cacheKey(_ source: URL, tools: FFmpegTools) throws -> String {
        // Include file identity and the exact tool binaries. The source fingerprint also invalidates track changes.
        let inputs = try [source, tools.ffmpeg, tools.ffprobe].map { url -> String in
            var info = stat()
            guard stat(url.path, &info) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
            }
            // ctime catches a same-size rewrite whose original modification time was restored.
            return [url.path, String(info.st_dev), String(info.st_ino), String(info.st_size),
                    String(info.st_mtimespec.tv_sec), String(info.st_mtimespec.tv_nsec),
                    String(info.st_ctimespec.tv_sec), String(info.st_ctimespec.tv_nsec)].joined(separator: "\0")
        }
        let input = (["lutty-matroska-v2"] + inputs).joined(separator: "\0")
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func metadataValue(_ tags: [String: String], keys: [String], maximumBytes: Int = 512) -> String? {
        for key in keys {
            guard let raw = tags.first(where: { $0.key.lowercased() == key })?.value,
                  raw.utf8.count <= maximumBytes, !raw.utf8.contains(0) else { continue }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return nil
    }

    static func languageTag(from tags: [String: String]?) -> String? {
        guard let tags, let value = metadataValue(tags, keys: ["language"], maximumBytes: 16),
              value.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { return nil }
        return value
    }
}

private actor MatroskaPreparationCache {
    typealias Prepared = MediaFormats.PreparedVideo

    private struct Flight {
        let generation: UUID
        let work: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Prepared, Error>]
    }

    /// Results without their leases, so remembering a result never keeps its file from eviction.
    private var completed: [String: Prepared] = [:]
    private var flights: [String: Flight] = [:]
    func value(for key: String, onHit: @Sendable () -> MatroskaCacheLease?,
               prepare: @escaping @Sendable () async throws -> Prepared) async throws -> Prepared {
        try Task.checkCancellation()
        if let cached = completed[key], let lease = onHit() {
            return Prepared(url: cached.url, warnings: cached.warnings, lease: lease)
        }
        completed[key] = nil
        let waiter = UUID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Prepared, Error>) in
                if flights[key] != nil {
                    flights[key]?.waiters[waiter] = continuation
                } else {
                    let generation = UUID()
                    let work = Task.detached(priority: .utility) {
                        let result: Result<Prepared, Error>
                        do { result = .success(try await prepare()) }
                        catch { result = .failure(error) }
                        await self.finish(key: key, generation: generation, result: result)
                    }
                    flights[key] = Flight(generation: generation, work: work, waiters: [waiter: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancel(key: key, waiter: waiter) }
        }
        try Task.checkCancellation()
        return result
    }

    private func cancel(key: String, waiter: UUID) {
        guard var flight = flights[key], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        if flight.waiters.isEmpty {
            flights[key] = nil
            flight.work.cancel()
        } else {
            flights[key] = flight
        }
        continuation.resume(throwing: CancellationError())
    }

    private func finish(key: String, generation: UUID, result: Result<Prepared, Error>) {
        guard let flight = flights[key], flight.generation == generation else { return }
        flights[key] = nil
        if case let .success(value) = result {
            if completed.count >= 128 { completed.removeAll(keepingCapacity: true) }
            completed[key] = Prepared(url: value.url, warnings: value.warnings)
        }
        for waiter in flight.waiters.values { waiter.resume(with: result) }
    }
}

struct MatroskaDiskCache: Sendable {
    static let defaultByteLimit: Int64 = 10 * 1024 * 1024 * 1024

    static var configuredByteLimit: Int64 {
        Int64(SettingsStore.shared.int(for: "cache.mkv.maxMB")) * 1024 * 1024
    }

    private struct Entry {
        let key: String
        let url: URL
        let bytes: Int64
        let date: Date
    }

    let directory: URL
    let byteLimit: Int64

    init(directory: URL, byteLimit: Int64 = defaultByteLimit) {
        self.directory = directory
        self.byteLimit = max(0, byteLimit)
    }

    func outputURL(for key: String) -> URL {
        directory.appending(path: key + ".mov")
    }

    func sourceURL(for key: String) -> URL {
        directory.appending(path: key + ".source")
    }

    func reuse(key: String, source: URL) -> Bool {
        lease(key: key, source: source) != nil
    }

    /// Marks an existing entry in use and returns its lease, or nil when there is no entry.
    func lease(key: String, source: URL) -> MatroskaCacheLease? {
        try? locked {
            let output = outputURL(for: key)
            guard FileManager.default.isReadableFile(atPath: output.path),
                  let lease = MatroskaCacheLease(url: output) else { return nil }
            recordUse(key: key, source: source)
            return lease
        }
    }

    @discardableResult
    func install(_ staging: URL, key: String, source: URL) throws -> MatroskaCacheLease? {
        try locked {
            let output = outputURL(for: key)
            if !FileManager.default.isReadableFile(atPath: output.path) {
                // Cache readers must only see a complete entry installed by atomic rename.
                let code = UnifyFileSystem.live.rename(staging, output, UInt32(RENAME_EXCL))
                guard code == 0 else { throw ExportPublication.error(code, at: output) }
            }
            let lease = MatroskaCacheLease(url: output)
            recordUse(key: key, source: source)
            return lease
        }
    }

    private func recordUse(key: String, source: URL) {
        touchFile(outputURL(for: key))
        let sidecar = sourceURL(for: key)
        if !FileManager.default.fileExists(atPath: sidecar.path) {
            try? Data(source.path.utf8).write(to: sidecar, options: .atomic)
        }
        // The entry being handed out is in use for this call even before its caller holds the lease.
        try? pruneUnlocked(protecting: key)
    }

    private func pruneUnlocked(protecting protectedKey: String) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let contents = try FileManager.default.contentsOfDirectory(at: directory,
                                                                   includingPropertiesForKeys: Array(keys),
                                                                   options: .skipsHiddenFiles)
        var entries: [Entry] = []
        var sidecars: [String: URL] = [:]
        for url in contents {
            let stem = url.deletingPathExtension().lastPathComponent
            guard isCacheKey(stem) else { continue }
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            switch url.pathExtension {
            case "mov":
                entries.append(Entry(key: stem, url: url, bytes: Int64(values?.fileSize ?? 0),
                                     date: values?.contentModificationDate ?? .distantPast))
            case "source":
                sidecars[stem] = url
            default:
                break
            }
        }

        // Entries in use count toward the budget but are never removed: the entry this call hands
        // out, and any file another caller or process still holds a lease on. An entry larger than
        // the whole budget is therefore kept exactly while it is in use, and is the first to go once
        // it is released. Disk use stays within max(budget, bytes in use).
        let files = FileManager.default
        var remaining: [Entry] = []
        var survivingKeys = Set<String>()
        var totalBytes: Int64 = 0
        for entry in entries {
            let sourcePath = sidecars[entry.key].flatMap {
                try? String(contentsOf: $0, encoding: .utf8)
            }
            // Older cache files have no source record. Reusing one records its source.
            let sourceExists = sourcePath.map { files.fileExists(atPath: $0) } ?? false
            if entry.key != protectedKey, !sourceExists, removeIfUnused(entry.url) { continue }
            remaining.append(entry)
            survivingKeys.insert(entry.key)
            totalBytes += entry.bytes
        }

        let evictionOrder = remaining.filter { $0.key != protectedKey }.sorted {
            let oversized = ($0.bytes > byteLimit, $1.bytes > byteLimit)
            if oversized.0 != oversized.1 { return oversized.0 }
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.key < $1.key
        }
        for entry in evictionOrder where totalBytes > byteLimit || entry.bytes > byteLimit {
            if removeIfUnused(entry.url) {
                survivingKeys.remove(entry.key)
                totalBytes -= entry.bytes
            }
        }

        for (key, sidecar) in sidecars where !survivingKeys.contains(key) {
            try? files.removeItem(at: sidecar)
        }
    }

    /// Removes a prepared file unless a lease holds it. The caller holds the directory lock, and
    /// leases are only taken under that lock, so no lease can start between the check and the unlink.
    private func removeIfUnused(_ url: URL) -> Bool {
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return (try? FileManager.default.removeItem(at: url)) != nil }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
        return (try? FileManager.default.removeItem(at: url)) != nil
    }

    private func isCacheKey(_ stem: String) -> Bool {
        stem.count == 64 && stem.allSatisfy(\.isHexDigit)
    }

    private func touchFile(_ url: URL) {
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        _ = futimens(descriptor, nil)
    }

    private func locked<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = directory.appending(path: ".lock")
        let descriptor = lock.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_CREAT | O_CLOEXEC | O_RDWR | O_NOFOLLOW, 0o600)
        }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw POSIXError(.EPERM)
        }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return try operation()
    }
}

/// Marks one prepared MOV in use with a shared `flock`. The pruner skips files it cannot lock
/// exclusively, in this process or any other, and the lock ends with the descriptor, including
/// when a process exits, so a crash never pins an entry.
final class MatroskaCacheLease: @unchecked Sendable {
    let url: URL
    private let descriptor: Int32

    init?(url: URL) {
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        self.url = url
        self.descriptor = descriptor
    }

    deinit { close(descriptor) }
}
