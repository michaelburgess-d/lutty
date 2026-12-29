#if os(macOS)
import Darwin
import Foundation

/// Homebrew distributes LASzip as a library without the command-line tools.
/// Copy through the public C API so LASzip owns the layout of each point record.
enum SurveyLASzip {
    static let paths = ["/opt/homebrew/opt/laszip/lib/liblaszip.8.dylib", "/usr/local/opt/laszip/lib/liblaszip.8.dylib"]

    static func expand(_ input: URL, to output: URL, library: URL) throws {
        guard let module = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else {
            throw SurveyError("Could not load the local LASzip library.")
        }
        defer { dlclose(module) }
        typealias Ref = UnsafeMutableRawPointer
        typealias Create = @convention(c) (UnsafeMutablePointer<Ref?>) -> Int32
        typealias Call = @convention(c) (Ref) -> Int32
        typealias Get = @convention(c) (Ref, UnsafeMutablePointer<Ref?>) -> Int32
        typealias SetValue = @convention(c) (Ref, Ref) -> Int32
        typealias Reader = @convention(c) (Ref, UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> Int32
        typealias Writer = @convention(c) (Ref, UnsafePointer<CChar>, Int32) -> Int32
        func symbol<T>(_ name: String, _: T.Type) throws -> T {
            guard let function = dlsym(module, "laszip_" + name) else { throw SurveyError("Incomplete LASzip installation.") }
            return unsafeBitCast(function, to: T.self)
        }
        let failure = SurveyError("Could not decode the LAZ survey. Check the file and available storage.")
        let create = try symbol("create", Create.self), destroy = try symbol("destroy", Call.self)
        let closeReader = try symbol("close_reader", Call.self), closeWriter = try symbol("close_writer", Call.self)
        var source: Ref?, destination: Ref?, header: Ref?, point: Ref?
        guard create(&source) == 0, let source else { throw failure }
        defer { _ = destroy(source) }
        guard create(&destination) == 0, let destination else { throw failure }
        defer { _ = destroy(destination) }
        var compressed: Int32 = 0
        guard try symbol("open_reader", Reader.self)(source, input.path, &compressed) == 0 else { throw failure }
        defer { _ = closeReader(source) }
        guard try symbol("get_header_pointer", Get.self)(source, &header) == 0, let header,
              try symbol("set_header", SetValue.self)(destination, header) == 0,
              try symbol("get_point_pointer", Get.self)(source, &point) == 0, let point else { throw failure }

        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 375) ?? Data()
        guard bytes.count >= 227 else { throw failure }
        let count: UInt64 = bytes.withUnsafeBytes { raw in
            if raw.count >= 375, raw.loadUnaligned(fromByteOffset: 94, as: UInt16.self) >= 375 {
                let extended = raw.loadUnaligned(fromByteOffset: 247, as: UInt64.self)
                if extended > 0 { return extended }
            }
            return UInt64(raw.loadUnaligned(fromByteOffset: 107, as: UInt32.self))
        }
        guard count > 0, count <= 20_000_000 else { throw SurveyError("Choose a LAZ tile with 1 to 20 million points.") }
        let read = try symbol("read_point", Call.self)
        let assign = try symbol("set_point", SetValue.self)
        let write = try symbol("write_point", Call.self)
        guard try symbol("open_writer", Writer.self)(destination, output.path, 0) == 0 else { throw failure }
        do {
            for i in 0..<count {
                if i % 4096 == 0 { try Task.checkCancellation() }
                guard read(source) == 0, assign(destination, point) == 0, write(destination) == 0 else { throw failure }
            }
        } catch {
            _ = closeWriter(destination)
            throw error
        }
        guard closeWriter(destination) == 0 else { throw failure }
    }
}
#endif
