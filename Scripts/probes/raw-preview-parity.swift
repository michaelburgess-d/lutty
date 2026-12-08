// Measures how far the viewer's RAW preview development is from the export's full-resolution development
// reduced to preview size, and the floor that resampling alone sets. Prints numbers; it is not a test.
//
//   swiftc -O Scripts/raw-preview-parity.swift -o /tmp/raw-preview-parity
//   /tmp/raw-preview-parity Samples/Media/Sony-a7IV.ARW [more.ARW ...]
//
// It mirrors Lutty's recipes with Core Image directly rather than importing LuttyCore, so it runs without a
// SwiftPM build: preview long edge 2400, Lanczos with clamped edges, Rec.709 working space, half-float.
// Rows:
//   reduced      CIRAWFilter developed at preview scale (the viewer before oversampling)
//   oversampled  developed at 2x preview scale, then Lanczos to preview size (the viewer now)
//   floor        the same full development reduced by Gaussian+bilinear instead of Lanczos
// Each row is the mean absolute RGB difference from the export, unfiltered and after 1- and 2-pixel blurs.
import CoreImage
import CoreVideo
import Foundation

let previewLongEdge: CGFloat = 2400
let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!
let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
func makeContext() -> CIContext {
    CIContext(options: [.workingColorSpace: rec709, .workingFormat: CIFormat.RGBAh.rawValue, .cacheIntermediates: false])
}
let context = makeContext()

func develop(_ url: URL, longEdge: CGFloat?) -> CIImage {
    guard let filter = CIRAWFilter(imageURL: url) else { fatalError("Cannot open \(url.path)") }
    if let longEdge {
        let native = max(filter.nativeSize.width, filter.nativeSize.height)
        if native > longEdge { filter.scaleFactor = Float(longEdge / native) }
    }
    let image = filter.outputImage!
    return image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
}
func lanczos(_ image: CIImage, to size: CGSize) -> CIImage {
    let e = image.extent
    let sx = size.width / e.width, sy = size.height / e.height
    guard sx < 1 || sy < 1 else { return image }
    return image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
        "inputScale": sy, "inputAspectRatio": sx / sy,
    ]).cropped(to: CGRect(origin: .zero, size: size))
}
func gaussianBilinear(_ image: CIImage, to size: CGSize) -> CIImage {
    let scale = size.width / image.extent.width
    return image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 0.5 / scale])
        .transformed(by: .init(scaleX: scale, y: scale)).cropped(to: CGRect(origin: .zero, size: size))
}
func pixels(_ image: CIImage, _ rect: CGRect) -> [SIMD4<Float>] {
    var out = [SIMD4<Float>](repeating: .zero, count: Int(rect.width * rect.height))
    context.render(image, toBitmap: &out, rowBytes: Int(rect.width) * 16, bounds: rect, format: .RGBAf,
                   colorSpace: rec709)
    return out
}
func meanDifference(_ a: CIImage, _ b: CIImage, blur: Double) -> Double {
    let rect = CGRect(origin: .zero, size: a.extent.size)
    func filtered(_ i: CIImage) -> CIImage {
        blur == 0 ? i : i.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": blur]).cropped(to: rect)
    }
    let pa = pixels(filtered(a), rect), pb = pixels(filtered(b), rect)
    var total = 0.0
    for i in pa.indices {
        let d = pa[i] - pb[i]
        total += Double(abs(d.x) + abs(d.y) + abs(d.z)) / 3
    }
    return total / Double(pa.count)
}
func materializeMilliseconds(_ make: () -> CIImage) -> Double {
    var samples: [Double] = []
    for _ in 0..<5 {
        let ctx = makeContext()
        let start = Date()
        let image = make()
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(image.extent.width), Int(image.extent.height), kCVPixelFormatType_64RGBAHalf,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        ctx.render(image, to: buffer!, bounds: CGRect(origin: .zero, size: image.extent.size), colorSpace: linear)
        samples.append(Date().timeIntervalSince(start) * 1000)
    }
    return samples.sorted()[2]
}

for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    let full = develop(url, longEdge: nil)
    let scale = previewLongEdge / max(full.extent.width, full.extent.height)
    let size = CGSize(width: (full.extent.width * scale).rounded(), height: (full.extent.height * scale).rounded())
    let export = lanczos(full, to: size)
    let rows: [(String, CIImage, (() -> CIImage)?)] = [
        ("reduced", develop(url, longEdge: previewLongEdge), { develop(url, longEdge: previewLongEdge) }),
        ("oversampled", lanczos(develop(url, longEdge: 2 * previewLongEdge), to: size),
         { lanczos(develop(url, longEdge: 2 * previewLongEdge), to: size) }),
        ("floor", gaussianBilinear(full, to: size), nil),
    ]
    print("\(url.lastPathComponent) full=\(Int(full.extent.width))x\(Int(full.extent.height)) preview=\(Int(size.width))x\(Int(size.height))")
    for (name, image, make) in rows {
        let time = make.map { String(format: " first-develop-median=%.0fms", materializeMilliseconds($0)) } ?? ""
        print(String(format: "  %-12@ mean=%.5f blur1=%.5f blur2=%.5f%@", name as NSString,
                     meanDifference(image, export, blur: 0), meanDifference(image, export, blur: 1),
                     meanDifference(image, export, blur: 2), time as NSString))
    }
}
