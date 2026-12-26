import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

enum ImageError: LocalizedError {
    case load(String)
    case encode(String)

    var errorDescription: String? {
        switch self {
        case .load(let m): m
        case .encode(let m): m
        }
    }
}

/// Képek átalakítása: beolvasás ImageIO-val (szükség esetén ffmpeggel), átméretezés,
/// majd írás ImageIO-val vagy – WebP esetén – a cwebp programmal.
enum ImageEngine {
    // MARK: Beállítások feloldása

    static func quality(settings s: ConversionSettings, format: OutputFormat) -> Double {
        if s.imageQuality > 0 { return clamp(s.imageQuality, 1, 100) }
        switch format.id {
        case "jpg": return 95
        case "heic": return 90
        case "avif": return 90
        case "webp": return 95
        case "jp2": return 95
        default: return 100
        }
    }

    static func usesLossless(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat) -> Bool {
        guard format.id == "webp" else { return false }
        if s.imageLossless >= 0 { return s.imageLossless == 1 }
        if s.imageQuality > 0 || info.kind == .video { return false }
        return info.image?.isLosslessSource ?? false
    }

    static func sourceSize(_ info: MediaInfo) -> (width: Int, height: Int) {
        if let i = info.image, info.kind == .image { return (i.width, i.height) }
        if let v = info.video.first { return (v.width, v.height) }
        if let i = info.image { return (i.width, i.height) }
        return (0, 0)
    }

    static func outputSize(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat) -> (width: Int, height: Int) {
        let src = sourceSize(info)
        var w = Double(max(src.width, 1)), h = Double(max(src.height, 1))
        switch s.resizeMode {
        case .none:
            break
        case .percent:
            let k = clamp(s.resizePercent, 1, 400) / 100
            w *= k; h *= k
        case .longEdge:
            let k = Double(max(s.resizeWidth, 1)) / max(w, h)
            if k < 1 { w *= k; h *= k }
        case .box:
            let k = min(Double(clamp(s.resizeWidth, 1, 100_000)) / w, Double(clamp(s.resizeHeight, 1, 100_000)) / h)
            w *= k; h *= k
        }
        // Nagyításnál ésszerű felső határ, hogy egy elírt szám ne foglalja le az összes memóriát.
        let area = w * h, limit = max(400e6, Double(src.width) * Double(src.height))
        if area > limit { let k = (limit / area).squareRoot(); w *= k; h *= k }
        if let maxDim = format.maxDimension, max(w, h) > Double(maxDim) {
            let k = Double(maxDim) / max(w, h)
            w *= k; h *= k
        }
        var wi = max(1, Int(w.rounded())), hi = max(1, Int(h.rounded()))
        if let sizes = format.squareSizes {
            let long = max(wi, hi)
            let side = sizes.last { $0 <= long } ?? sizes.first ?? long
            wi = side; hi = side
        }
        return (wi, hi)
    }

    static func roughBytes(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat) -> Int64 {
        let size = outputSize(info: info, settings: s, format: format)
        let px = Double(size.width * size.height)
        let q = pow(quality(settings: s, format: format) / 100, 4)
        let alpha = info.image?.hasAlpha ?? false
        let perPixel: Double
        switch format.id {
        case "jpg", "jp2": perPixel = 0.05 + 0.5 * q
        case "heic": perPixel = 0.03 + 0.25 * q
        case "avif": perPixel = 0.03 + 0.22 * q
        case "webp": perPixel = usesLossless(info: info, settings: s, format: format) ? 1.3 : 0.04 + 0.33 * q
        case "png": perPixel = alpha ? 2.0 : 1.5
        case "tiff": perPixel = 2.2
        case "gifimg": perPixel = 0.6
        case "bmp", "tga": perPixel = alpha ? 4 : 3
        case "psd": perPixel = 2.5
        case "pdf": perPixel = 1.2
        case "exr": perPixel = 4
        default: perPixel = 1.5
        }
        return Int64(px * perPixel + 600)
    }

    // MARK: Beolvasás

    struct Loaded {
        let image: CGImage
        let properties: [CFString: Any]
    }

    private static let cacheLock = NSLock()
    private static var cachedKey = ""
    private static var cachedLoaded: Loaded?

    private static func loadKey(_ info: MediaInfo, _ s: ConversionSettings) -> String {
        "\(info.url.path)|\(info.fileSize)|\(info.kind == .video ? s.frameTime : 0)"
    }

    static func load(info: MediaInfo, settings s: ConversionSettings, tools: FFTools, workDir: URL) throws -> Loaded {
        let key = loadKey(info, s)
        cacheLock.lock()
        if cachedKey == key, let c = cachedLoaded { cacheLock.unlock(); return c }
        cacheLock.unlock()

        var decoded: Data?
        if info.kind == .video || info.image?.viaFFmpeg == true {
            guard let ffmpeg = tools.ffmpeg else { throw ImageError.load(L("Az ffmpeg nem található.")) }
            let tmp = workDir.appendingPathComponent("frame-\(UUID().uuidString).png")
            var args = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error"]
            if info.kind == .video {
                let t = clamp(s.frameTime, 0, max(info.duration - 0.05, 0))
                if t > 0 { args += ["-ss", String(format: "%.3f", t)] }
            }
            args += ["-i", info.url.path]
            if let v = info.video.first { args += ["-map", "0:\(v.index)"] }
            args += ["-frames:v", "1", "-update", "1", tmp.path]
            let res = Shell.run(ffmpeg, args, timeout: 120)
            guard res.ok, FileManager.default.fileExists(atPath: tmp.path) else {
                throw ImageError.load(L("A kép nem olvasható be: {1}", res.err.split(separator: "\n").last.map(String.init) ?? L("ismeretlen hiba")))
            }
            // Memóriából olvassuk: az ImageIO terhelt gépen eldobhatja a kibontott képet, és újraolvasná a forrást,
            // de az ideiglenes fájl addigra már nincs meg.
            decoded = try Data(contentsOf: tmp)
        }

        let source = decoded.map { CGImageSourceCreateWithData($0 as CFData, nil) } ?? CGImageSourceCreateWithURL(info.url as CFURL, nil)
        guard let src = source, CGImageSourceGetCount(src) > 0 else {
            throw ImageError.load(L("A kép nem olvasható be."))
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        var image: CGImage?
        if orientation != 1 {
            // A tájolást a képpontokba égetjük, így minden célformátumban helyesen áll.
            let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(pw, ph, 1),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }
        if image == nil {
            image = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard let image else { throw ImageError.load(L("A kép nem dekódolható.")) }
        let loaded = Loaded(image: image, properties: props)
        cacheLock.lock()
        cachedKey = key
        cachedLoaded = loaded
        cacheLock.unlock()
        return loaded
    }

    static func clearCache() {
        cacheLock.lock()
        cachedKey = ""
        cachedLoaded = nil
        cacheLock.unlock()
    }

    // MARK: Előkészítés

    private static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    /// Átméretezi, szükség esetén fehér háttérre teríti, illetve négyzetre igazítja a képet.
    static func prepare(_ image: CGImage, width: Int, height: Int, format: OutputFormat) -> CGImage? {
        let alpha = hasAlpha(image)
        let keepAlpha = alpha && format.imageAlpha
        let model = image.colorSpace?.model
        let supportedModel = model == .rgb || model == .monochrome
        let needsRedraw = image.width != width || image.height != height || (alpha && !format.imageAlpha) || !supportedModel
            || format.squareSizes != nil
        guard needsRedraw else { return image }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let useGray = model == .monochrome && !keepAlpha
        let space: CGColorSpace = useGray ? (image.colorSpace ?? CGColorSpaceCreateDeviceGray())
            : (model == .rgb ? (image.colorSpace ?? srgb) : srgb)
        let deep = image.bitsPerComponent > 8
        let alphaInfo: CGImageAlphaInfo = useGray ? .none : (keepAlpha ? .premultipliedLast : .noneSkipLast)

        func makeContext(_ cs: CGColorSpace, bits: Int, info: CGImageAlphaInfo) -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0, space: cs,
                      bitmapInfo: info.rawValue)
        }
        guard let ctx = makeContext(space, bits: deep ? 16 : 8, info: alphaInfo)
            ?? makeContext(space, bits: 8, info: alphaInfo)
            ?? makeContext(srgb, bits: 8, info: keepAlpha ? .premultipliedLast : .noneSkipLast) else { return nil }

        ctx.interpolationQuality = .high
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        if !keepAlpha {
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(full)
        }
        var rect = full
        if format.squareSizes != nil {
            // Arányos beillesztés a négyzet közepére.
            let k = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
            let w = Double(image.width) * k, h = Double(image.height) * k
            rect = CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h)
        }
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    private static func destinationProperties(_ source: [CFString: Any], keep: Bool, width: Int, height: Int,
                                              format: OutputFormat, quality: Double) -> [CFString: Any] {
        var out: [CFString: Any] = [:]
        if keep {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                        kCGImagePropertyTIFFDictionary, kCGImagePropertyExifAuxDictionary] {
                if let v = source[key] { out[key] = v }
            }
            if var exif = out[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = width
                exif[kCGImagePropertyExifPixelYDimension] = height
                out[kCGImagePropertyExifDictionary] = exif
            }
        }
        if let dpi = source[kCGImagePropertyDPIWidth] { out[kCGImagePropertyDPIWidth] = dpi }
        if let dpi = source[kCGImagePropertyDPIHeight] { out[kCGImagePropertyDPIHeight] = dpi }
        // A tájolás már a képpontokban van.
        out[kCGImagePropertyOrientation] = 1
        var tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        if format.id == "tiff" { tiff[kCGImagePropertyTIFFCompression] = 5 }   // LZW – veszteségmentes
        out[kCGImagePropertyTIFFDictionary] = tiff
        if format.imageLossy { out[kCGImageDestinationLossyCompressionQuality] = quality / 100 }
        return out
    }

    private struct Prepared {
        /// Egy vagy több (ikonoknál: méretenként egy) kép a hozzá tartozó tulajdonságokkal.
        var frames: [(image: CGImage, properties: [CFString: Any])]
        var image: CGImage { frames[0].image }
        var properties: [CFString: Any] { frames[0].properties }

        init(image: CGImage, properties: [CFString: Any]) { frames = [(image, properties)] }
        init(frames: [(image: CGImage, properties: [CFString: Any])]) { self.frames = frames }
    }

    /// Az ikonfájlokba kerülő méretek (képpont, DPI): a 144 DPI-s változatok a Retina-párok.
    private static func iconEntries(format: OutputFormat, master: Int) -> [(px: Int, dpi: Double)] {
        let all: [(px: Int, dpi: Double)] = format.id == "icns"
            ? [(1024, 144), (512, 72), (512, 144), (256, 72), (256, 144), (128, 72), (64, 144), (32, 72), (32, 144), (16, 72)]
            : [(256, 72), (128, 72), (64, 72), (48, 72), (32, 72), (16, 72)]
        let list = all.filter { $0.px <= master }
        return list.isEmpty ? [(master, 72)] : list
    }

    private static func prepared(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat, tools: FFTools,
                                 workDir: URL) throws -> Prepared {
        let loaded = try load(info: info, settings: s, tools: tools, workDir: workDir)
        // A kimeneti méretet a ténylegesen betöltött képből számoljuk.
        var actual = info
        var details = info.image ?? ImageDetails()
        details.width = loaded.image.width
        details.height = loaded.image.height
        actual.image = details
        actual.kind = .image
        let size = outputSize(info: actual, settings: s, format: format)
        guard let image = prepare(loaded.image, width: size.width, height: size.height, format: format) else {
            throw ImageError.encode(L("A kép feldolgozása nem sikerült (túl nagy méret?)."))
        }
        if format.squareSizes != nil {
            // Ikon: a legnagyobb méretből minden kisebb szabványos méret is belekerül.
            var frames: [(image: CGImage, properties: [CFString: Any])] = []
            for entry in iconEntries(format: format, master: size.width) {
                guard let scaled = entry.px == image.width ? image : prepare(image, width: entry.px, height: entry.px, format: format)
                else { continue }
                frames.append((scaled, [kCGImagePropertyDPIWidth: entry.dpi, kCGImagePropertyDPIHeight: entry.dpi]))
            }
            guard !frames.isEmpty else { throw ImageError.encode(L("Az ikon előkészítése nem sikerült.")) }
            return Prepared(frames: frames)
        }
        let props = destinationProperties(loaded.properties, keep: s.keepMetadata, width: size.width, height: size.height,
                                          format: format, quality: quality(settings: s, format: format))
        return Prepared(image: image, properties: props)
    }

    // MARK: Írás

    private static func writeImageIO(_ p: Prepared, type: String, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, p.frames.count, nil) else {
            throw ImageError.encode(L("Ez a formátum nem írható ezen a rendszeren."))
        }
        for f in p.frames { CGImageDestinationAddImage(dest, f.image, f.properties as CFDictionary) }
        guard CGImageDestinationFinalize(dest) else { throw ImageError.encode(L("A kép mentése nem sikerült.")) }
    }

    private static func encodeImageIO(_ p: Prepared, type: String) throws -> Int64 {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type as CFString, p.frames.count, nil) else {
            throw ImageError.encode(L("Ez a formátum nem írható ezen a rendszeren."))
        }
        for f in p.frames { CGImageDestinationAddImage(dest, f.image, f.properties as CFDictionary) }
        guard CGImageDestinationFinalize(dest) else { throw ImageError.encode(L("A kép kódolása nem sikerült.")) }
        return Int64(data.length)
    }

    private static func writeWebP(_ p: Prepared, info: MediaInfo, settings s: ConversionSettings, format: OutputFormat,
                                  tools: FFTools, workDir: URL, to url: URL) throws {
        guard let cwebp = tools.cwebp else { throw ImageError.encode(L("A WebP-kódoló (cwebp) nem található.")) }
        let png = workDir.appendingPathComponent("webp-src-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        var pngProps = p.properties
        pngProps[kCGImageDestinationLossyCompressionQuality] = nil
        try writeImageIO(Prepared(image: p.image, properties: pngProps), type: "public.png", to: png)
        var args: [String]
        if usesLossless(info: info, settings: s, format: format) {
            args = ["-lossless", "-z", "6", "-exact"]
        } else {
            args = ["-q", String(format: "%.0f", quality(settings: s, format: format)), "-m", "5", "-sharp_yuv"]
        }
        args += ["-metadata", s.keepMetadata ? "all" : "icc", "-quiet", "-mt", png.path, "-o", url.path]
        let res = Shell.run(cwebp, args, timeout: 300)
        guard res.ok, FileManager.default.fileExists(atPath: url.path) else {
            throw ImageError.encode(L("A WebP-kódolás nem sikerült: {1}", res.err.split(separator: "\n").last.map(String.init) ?? ""))
        }
    }

    /// Átalakítja a képet, és visszaadja a kimenet méretét bájtban.
    @discardableResult
    static func convert(info: MediaInfo, settings s: ConversionSettings, output: URL, tools: FFTools = .shared,
                        workDir: URL) throws -> Int64 {
        let format = s.format
        let p = try prepared(info: info, settings: s, format: format, tools: tools, workDir: workDir)
        if format.viaCwebp {
            try writeWebP(p, info: info, settings: s, format: format, tools: tools, workDir: workDir, to: output)
        } else if let type = format.utType {
            try writeImageIO(p, type: type, to: output)
        } else {
            throw ImageError.encode(L("Ismeretlen képformátum."))
        }
        return (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Pontos méret: a képet ténylegesen lekódolja (memóriába vagy ideiglenes fájlba).
    static func measure(info: MediaInfo, settings s: ConversionSettings, tools: FFTools = .shared, workDir: URL) throws -> Int64 {
        let format = s.format
        let p = try prepared(info: info, settings: s, format: format, tools: tools, workDir: workDir)
        if format.viaCwebp {
            let tmp = workDir.appendingPathComponent("measure-\(UUID().uuidString).webp")
            defer { try? FileManager.default.removeItem(at: tmp) }
            try writeWebP(p, info: info, settings: s, format: format, tools: tools, workDir: workDir, to: tmp)
            return (try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let type = format.utType else { throw ImageError.encode(L("Ismeretlen képformátum.")) }
        return try encodeImageIO(p, type: type)
    }
}
