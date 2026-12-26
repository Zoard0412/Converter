import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaKind: String, CaseIterable, Identifiable {
    case video, audio, image
    var id: String { rawValue }
    var title: String {
        switch self {
        case .video: L("Videó")
        case .audio: L("Hang")
        case .image: L("Kép")
        }
    }
    var symbol: String {
        switch self {
        case .video: "film"
        case .audio: "waveform"
        case .image: "photo"
        }
    }
}

struct VideoStream: Hashable {
    var index = 0
    var codec = ""
    var profile: String?
    /// Megjelenítési méret (forgatás és képpontarány alkalmazása után).
    var width = 0
    var height = 0
    var pixFmt = ""
    var bitDepth = 8
    var fps = 0.0
    var bitrate: Double?
    var bitrateIsEstimated = false
    var frameCount: Int?
    var rotation = 0
    var isHDR = false
    var hasAlpha = false
    var isInterlaced = false
    var nonSquarePixels = false
    var colorTransfer: String?
}

struct AudioStream: Hashable {
    var index = 0
    var codec = ""
    var profile: String?
    var channels = 2
    var layout: String?
    var sampleRate = 44100
    var bitrate: Double?
    var bitDepth: Int?
    var sampleFmt = ""
    var language: String?
    var title: String?

    var isLossless: Bool {
        codec.hasPrefix("pcm_") || ["flac", "alac", "ape", "wavpack", "tta", "truehd", "mlp", "tak", "shorten"].contains(codec)
            || (codec == "dts" && (profile ?? "").contains("HD MA"))
    }
    var isFloat: Bool { sampleFmt.hasPrefix("flt") || sampleFmt.hasPrefix("dbl") }
}

struct SubtitleStream: Hashable {
    var index = 0
    var codec = ""
    var language: String?
    var isText: Bool { ["subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text"].contains(codec) }
}

struct ImageDetails: Hashable {
    /// Megjelenítési méret (EXIF-tájolás alkalmazása után).
    var width = 0
    var height = 0
    var bitDepth = 8
    var hasAlpha = false
    var colorModel: String?
    var profileName: String?
    var dpi: Double?
    var orientation = 1
    var typeID: String?
    var frameCount = 1
    /// Az ImageIO nem tudja olvasni, az ffmpeg dekódolja.
    var viaFFmpeg = false

    var isLosslessSource: Bool {
        guard let t = typeID else { return false }
        return ["public.png", "public.tiff", "com.microsoft.bmp", "com.compuserve.gif", "com.truevision.tga-image",
                "com.adobe.photoshop-image", "com.ilm.openexr-image", "com.apple.icns", "com.microsoft.ico",
                "public.pbm"].contains(t) || t.contains("raw-image")
    }
}

struct MediaInfo {
    var url: URL
    var kind: MediaKind
    var formatName = ""
    var formatLong = ""
    var duration = 0.0
    var fileSize: Int64 = 0
    var bitrate: Double?
    var video: [VideoStream] = []
    var audio: [AudioStream] = []
    var subtitles: [SubtitleStream] = []
    var coverCodec: String?
    var coverIndex: Int?
    var image: ImageDetails?
    var chapterCount = 0

    var fileExtension: String { url.pathExtension.lowercased() }
}

enum ProbeError: LocalizedError {
    case toolsMissing
    case unreadable(String)
    case noMedia

    var errorDescription: String? {
        switch self {
        case .toolsMissing: L("Az ffmpeg nem található.")
        case .unreadable(let m): m.isEmpty ? L("A fájl nem olvasható.") : m
        case .noMedia: L("Nem található benne videó-, hang- vagy képadat.")
        }
    }
}

// MARK: - Elemzés

enum MediaProbe {
    static func probe(_ url: URL, tools: FFTools = .shared) throws -> MediaInfo {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let ext = url.pathExtension.lowercased()
        let looksLikeImage = UTType(filenameExtension: ext)?.conforms(to: .image) ?? false

        if looksLikeImage, let details = probeImageIO(url) {
            // Animált GIF / APNG: videóként kezeljük, ha az ffmpeg több képkockát lát benne.
            if details.frameCount > 1, ["gif", "png", "apng"].contains(ext),
               var ff = try? probeFF(url, size: size, tools: tools), ff.kind == .video,
               ff.duration > 0, let v = ff.video.first, (v.frameCount ?? 2) > 1 {
                ff.image = details
                return ff
            }
            var info = MediaInfo(url: url, kind: .image)
            info.fileSize = size
            info.image = details
            info.formatName = details.typeID ?? ext
            info.formatLong = typeDescription(details.typeID, ext: ext)
            return info
        }

        do {
            return try probeFF(url, size: size, tools: tools)
        } catch {
            if let details = probeImageIO(url) {
                var info = MediaInfo(url: url, kind: .image)
                info.fileSize = size
                info.image = details
                info.formatName = details.typeID ?? ext
                info.formatLong = typeDescription(details.typeID, ext: ext)
                return info
            }
            throw error
        }
    }

    static func typeDescription(_ typeID: String?, ext: String) -> String {
        if let typeID, let t = UTType(typeID) {
            if let preferred = t.preferredFilenameExtension { return preferred.uppercased() }
            if let d = t.localizedDescription { return d }
        }
        return ext.uppercased()
    }

    // MARK: ImageIO

    static func probeImageIO(_ url: URL) -> ImageDetails? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(src)
        guard count > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else { return nil }
        var d = ImageDetails()
        d.orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if d.orientation >= 5 {
            d.width = h; d.height = w
        } else {
            d.width = w; d.height = h
        }
        d.bitDepth = (props[kCGImagePropertyDepth] as? NSNumber)?.intValue ?? 8
        d.hasAlpha = (props[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue ?? false
        d.colorModel = props[kCGImagePropertyColorModel] as? String
        d.profileName = props[kCGImagePropertyProfileName] as? String
        d.dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        d.typeID = CGImageSourceGetType(src) as String?
        d.frameCount = count
        return d
    }

    // MARK: ffprobe

    private static func str(_ d: [String: Any], _ k: String) -> String? {
        if let s = d[k] as? String { return s }
        if let n = d[k] as? NSNumber { return n.stringValue }
        return nil
    }

    private static func int(_ d: [String: Any], _ k: String) -> Int? {
        if let n = d[k] as? NSNumber { return n.intValue }
        if let s = d[k] as? String { return Int(s) ?? Double(s).map { Int($0) } }
        return nil
    }

    private static func dbl(_ d: [String: Any], _ k: String) -> Double? {
        if let n = d[k] as? NSNumber { return n.doubleValue }
        if let s = d[k] as? String { return Double(s) }
        return nil
    }

    private static func rational(_ s: String?) -> Double {
        guard let s else { return 0 }
        let p = s.split(separator: "/")
        if p.count == 2, let a = Double(p[0]), let b = Double(p[1]), b != 0 { return a / b }
        return Double(s) ?? 0
    }

    private static func lowerTags(_ d: [String: Any]) -> [String: String] {
        guard let tags = d["tags"] as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in tags {
            if let s = v as? String { out[k.lowercased()] = s } else if let n = v as? NSNumber { out[k.lowercased()] = n.stringValue }
        }
        return out
    }

    static func bitDepth(pixFmt: String) -> Int {
        for (needle, depth) in [("p010", 10), ("p012", 12), ("p016", 16), ("10le", 10), ("10be", 10), ("12le", 12), ("12be", 12),
                                ("14le", 14), ("14be", 14), ("16le", 16), ("16be", 16), ("48", 16), ("64", 16), ("f32", 32)] {
            if pixFmt.contains(needle) { return depth }
        }
        return 8
    }

    static func hasAlpha(pixFmt: String) -> Bool {
        pixFmt.hasPrefix("yuva") || pixFmt.hasPrefix("gbrap") || pixFmt.hasPrefix("rgba") || pixFmt.hasPrefix("bgra")
            || pixFmt.hasPrefix("argb") || pixFmt.hasPrefix("abgr") || pixFmt.hasPrefix("ya") || pixFmt == "pal8"
    }

    static func probeFF(_ url: URL, size: Int64, tools: FFTools) throws -> MediaInfo {
        guard let ffprobe = tools.ffprobe else { throw ProbeError.toolsMissing }
        let res = Shell.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams",
                                      "-show_chapters", url.path], timeout: 60)
        guard res.ok, let root = try? JSONSerialization.jsonObject(with: res.stdout) as? [String: Any] else {
            let line = res.err.split(separator: "\n").last.map(String.init) ?? ""
            // Az ffprobe üzenete "útvonal: ok" alakú; az útvonal nélkül, érthetően adjuk vissza.
            let reason = line.replacingOccurrences(of: url.path + ": ", with: "")
            if line.isEmpty || reason.contains("Invalid data found") {
                throw ProbeError.unreadable(L("Nem médiafájl, vagy a formátuma nem ismerhető fel."))
            }
            if reason.contains("No such file") { throw ProbeError.unreadable(L("A fájl nem található.")) }
            if reason.contains("Permission denied") || reason.contains("Operation not permitted") {
                throw ProbeError.unreadable(L("A fájl nem olvasható (nincs hozzáférési engedély)."))
            }
            throw ProbeError.unreadable(L("Nem olvasható: {1}", reason))
        }
        let format = root["format"] as? [String: Any] ?? [:]
        let streams = root["streams"] as? [[String: Any]] ?? []

        var info = MediaInfo(url: url, kind: .video)
        info.fileSize = size > 0 ? size : Int64(dbl(format, "size") ?? 0)
        info.formatName = str(format, "format_name") ?? ""
        info.formatLong = str(format, "format_long_name") ?? info.formatName
        info.duration = dbl(format, "duration") ?? 0
        info.bitrate = dbl(format, "bit_rate")
        info.chapterCount = (root["chapters"] as? [Any])?.count ?? 0

        for s in streams {
            let type = str(s, "codec_type") ?? ""
            let codec = str(s, "codec_name") ?? "unknown"
            let tags = lowerTags(s)
            let disposition = s["disposition"] as? [String: Any] ?? [:]
            let streamBitrate = dbl(s, "bit_rate") ?? tags.first { $0.key == "bps" || $0.key.hasPrefix("bps-") }.flatMap { Double($0.value) }
            switch type {
            case "video":
                if (int(disposition, "attached_pic") ?? 0) == 1 {
                    if info.coverCodec == nil { info.coverCodec = codec; info.coverIndex = int(s, "index") }
                    continue
                }
                var v = VideoStream()
                v.index = int(s, "index") ?? 0
                v.codec = codec
                v.profile = str(s, "profile")
                var w = int(s, "width") ?? 0, h = int(s, "height") ?? 0
                if let sar = str(s, "sample_aspect_ratio") {
                    let p = sar.split(separator: ":")
                    if p.count == 2, let a = Double(p[0]), let b = Double(p[1]), a > 0, b > 0, abs(a / b - 1) > 0.005 {
                        w = Int((Double(w) * a / b).rounded())
                        v.nonSquarePixels = true
                    }
                }
                var rotation = 0
                if let side = s["side_data_list"] as? [[String: Any]] {
                    for sd in side { if let r = dbl(sd, "rotation") { rotation = Int(r.rounded()) } }
                }
                if rotation == 0, let r = tags["rotate"].flatMap({ Int($0) }) { rotation = r }
                v.rotation = rotation
                if abs(rotation) % 180 == 90 { swap(&w, &h) }
                v.width = w
                v.height = h
                v.pixFmt = str(s, "pix_fmt") ?? ""
                v.bitDepth = bitDepth(pixFmt: v.pixFmt)
                v.hasAlpha = hasAlpha(pixFmt: v.pixFmt)
                let avg = rational(str(s, "avg_frame_rate")), real = rational(str(s, "r_frame_rate"))
                if avg > 0, real > 0, real <= 240, abs(avg - real) / real < 0.02 {
                    v.fps = real
                } else if avg > 0 {
                    v.fps = avg
                } else {
                    v.fps = real <= 240 ? real : 0
                }
                v.bitrate = streamBitrate
                v.frameCount = int(s, "nb_frames")
                let transfer = str(s, "color_transfer")
                v.colorTransfer = transfer
                v.isHDR = transfer == "smpte2084" || transfer == "arib-std-b67"
                let field = str(s, "field_order") ?? ""
                v.isInterlaced = ["tt", "bb", "tb", "bt"].contains(field)
                info.video.append(v)
            case "audio":
                var a = AudioStream()
                a.index = int(s, "index") ?? 0
                a.codec = codec
                a.profile = str(s, "profile")
                a.channels = int(s, "channels") ?? 2
                a.layout = str(s, "channel_layout")
                a.sampleRate = int(s, "sample_rate") ?? 44100
                a.sampleFmt = str(s, "sample_fmt") ?? ""
                a.bitrate = streamBitrate
                if let raw = int(s, "bits_per_raw_sample"), raw > 0 {
                    a.bitDepth = raw
                } else if let bps = int(s, "bits_per_sample"), bps > 0 {
                    a.bitDepth = bps
                } else if a.sampleFmt.hasPrefix("s16") {
                    a.bitDepth = 16
                } else if a.sampleFmt.hasPrefix("s32") {
                    a.bitDepth = 24
                } else if a.sampleFmt.hasPrefix("u8") {
                    a.bitDepth = 8
                } else if a.sampleFmt.hasPrefix("flt") {
                    a.bitDepth = 32
                }
                a.language = tags["language"].flatMap { $0 == "und" ? nil : $0 }
                a.title = tags["title"]
                info.audio.append(a)
            case "subtitle":
                var sub = SubtitleStream()
                sub.index = int(s, "index") ?? 0
                sub.codec = codec
                sub.language = tags["language"].flatMap { $0 == "und" ? nil : $0 }
                info.subtitles.append(sub)
            default:
                continue
            }
        }

        // Típus meghatározása
        let name = info.formatName
        let stillFormat = name.hasSuffix("_pipe") || name == "image2" || name == "ico" || name == "tiff_pipe"
        if !info.video.isEmpty, stillFormat || (info.duration <= 0 && info.audio.isEmpty && (info.video[0].frameCount ?? 1) <= 1) {
            let v = info.video[0]
            var d = ImageDetails()
            d.width = v.width; d.height = v.height
            d.bitDepth = v.bitDepth
            d.hasAlpha = v.hasAlpha
            d.viaFFmpeg = true
            d.typeID = nil
            info.kind = .image
            info.image = d
            info.formatLong = v.codec.uppercased()
            info.duration = 0
            return info
        }
        if !info.video.isEmpty {
            info.kind = .video
        } else if !info.audio.isEmpty {
            info.kind = .audio
        } else {
            throw ProbeError.noMedia
        }

        // Hiányzó bitráták pótlása
        let total = info.bitrate ?? (info.duration > 0 ? Double(info.fileSize) * 8 / info.duration : nil)
        for i in info.audio.indices where info.audio[i].bitrate == nil {
            let a = info.audio[i]
            if a.codec.hasPrefix("pcm_"), let bits = a.bitDepth {
                info.audio[i].bitrate = Double(a.sampleRate * a.channels * bits)
            } else if info.video.isEmpty, info.audio.count == 1, let total {
                info.audio[i].bitrate = total
            }
        }
        if !info.video.isEmpty, info.video[0].bitrate == nil, let total {
            let audioSum = info.audio.reduce(0.0) { $0 + ($1.bitrate ?? Double($1.channels) * 64_000) }
            info.video[0].bitrate = max(total - audioSum, total * 0.3)
            info.video[0].bitrateIsEstimated = true
        }
        if !info.video.isEmpty, info.video[0].frameCount == nil, info.video[0].fps > 0, info.duration > 0 {
            info.video[0].frameCount = Int((info.video[0].fps * info.duration).rounded())
        }
        return info
    }
}

// MARK: - Megjelenítés

enum CodecNames {
    static func video(_ probe: String) -> String {
        switch probe {
        case "h264": "H.264"
        case "hevc": "H.265 (HEVC)"
        case "av1": "AV1"
        case "vp9": "VP9"
        case "vp8": "VP8"
        case "prores": "ProRes"
        case "dnxhd": "DNxHD/HR"
        case "mpeg4": "MPEG-4"
        case "mpeg2video": "MPEG-2"
        case "mpeg1video": "MPEG-1"
        case "mjpeg": "Motion JPEG"
        case "msmpeg4v3", "msmpeg4v2": "MS-MPEG4"
        case "wmv1", "wmv2", "wmv3": "WMV"
        case "vc1": "VC-1"
        case "flv1": "FLV1"
        case "theora": "Theora"
        case "vvc": "H.266 (VVC)"
        case "rawvideo": L("tömörítetlen")
        case "gif": "GIF"
        case "dvvideo": "DV"
        default: probe.uppercased()
        }
    }

    static func audio(_ probe: String) -> String {
        if probe.hasPrefix("pcm_") { return "PCM" }
        switch probe {
        case "aac": return "AAC"
        case "mp3": return "MP3"
        case "opus": return "Opus"
        case "vorbis": return "Vorbis"
        case "flac": return "FLAC"
        case "alac": return "ALAC"
        case "ac3": return "AC-3"
        case "eac3": return "E-AC-3"
        case "dts": return "DTS"
        case "truehd": return "TrueHD"
        case "wmav1", "wmav2", "wmapro": return "WMA"
        case "mp2": return "MP2"
        case "amr_nb", "amr_wb": return "AMR"
        default: return probe.uppercased()
        }
    }
}

extension MediaInfo {
    /// Rövid, egysoros leírás a listához.
    var summary: String {
        switch kind {
        case .image:
            guard let i = image else { return formatLong }
            var parts = [formatLong, "\(i.width)×\(i.height)"]
            if i.bitDepth > 8 { parts.append("\(i.bitDepth) bit") }
            if i.hasAlpha { parts.append(L("átlátszó")) }
            return parts.joined(separator: " · ")
        case .audio:
            guard let a = audio.first else { return formatLong }
            var parts = [CodecNames.audio(a.codec), Fmt.channels(a.channels), Fmt.sampleRate(a.sampleRate)]
            if let b = a.bitrate { parts.append(Fmt.bitrate(b)) }
            parts.append(Fmt.duration(duration))
            return parts.joined(separator: " · ")
        case .video:
            guard let v = video.first else { return formatLong }
            var parts = [CodecNames.video(v.codec), "\(v.width)×\(v.height)"]
            if v.fps > 0 { parts.append(Fmt.fps(v.fps) + " fps") }
            if v.isHDR { parts.append("HDR") } else if v.bitDepth > 8 { parts.append("\(v.bitDepth) bit") }
            parts.append(Fmt.duration(duration))
            return parts.joined(separator: " · ")
        }
    }
}
