import Foundation
import ImageIO

// MARK: - Videokodekek

enum VCodec: String, CaseIterable, Identifiable, Hashable {
    case h264, hevc, av1, vp9, vp8, prores, dnxhr, mpeg4, mpeg2, mpeg1, mjpeg, wmv2, flv1, ffv1
    var id: String { rawValue }

    var title: String {
        switch self {
        case .h264: "H.264 (AVC)"
        case .hevc: "H.265 (HEVC)"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .vp8: "VP8"
        case .prores: "Apple ProRes"
        case .dnxhr: "Avid DNxHR"
        case .mpeg4: "MPEG-4 (Xvid)"
        case .mpeg2: "MPEG-2"
        case .mpeg1: "MPEG-1"
        case .mjpeg: "Motion JPEG"
        case .wmv2: "Windows Media Video"
        case .flv1: "Sorenson (FLV1)"
        case .ffv1: L("FFV1 (veszteségmentes)")
        }
    }

    var shortTitle: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "H.265"
        case .av1: "AV1"
        case .vp9: "VP9"
        case .vp8: "VP8"
        case .prores: "ProRes"
        case .dnxhr: "DNxHR"
        case .mpeg4: "MPEG-4"
        case .mpeg2: "MPEG-2"
        case .mpeg1: "MPEG-1"
        case .mjpeg: "MJPEG"
        case .wmv2: "WMV"
        case .flv1: "FLV1"
        case .ffv1: "FFV1"
        }
    }

    /// Az ffprobe által jelentett kodeknevek, amelyek ennek felelnek meg.
    var probeNames: [String] {
        switch self {
        case .h264: ["h264"]
        case .hevc: ["hevc"]
        case .av1: ["av1"]
        case .vp9: ["vp9"]
        case .vp8: ["vp8"]
        case .prores: ["prores"]
        case .dnxhr: ["dnxhd"]
        case .mpeg4: ["mpeg4"]
        case .mpeg2: ["mpeg2video"]
        case .mpeg1: ["mpeg1video"]
        case .mjpeg: ["mjpeg"]
        case .wmv2: ["wmv2"]
        case .flv1: ["flv1"]
        case .ffv1: ["ffv1"]
        }
    }

    var softwareEncoders: [String] {
        switch self {
        case .h264: ["libx264"]
        case .hevc: ["libx265"]
        case .av1: ["libsvtav1"]
        case .vp9: ["libvpx-vp9"]
        case .vp8: ["libvpx"]
        case .prores: ["prores_ks", "prores"]
        case .dnxhr: ["dnxhd"]
        case .mpeg4: ["mpeg4"]
        case .mpeg2: ["mpeg2video"]
        case .mpeg1: ["mpeg1video"]
        case .mjpeg: ["mjpeg"]
        case .wmv2: ["wmv2"]
        case .flv1: ["flv"]
        case .ffv1: ["ffv1"]
        }
    }

    var hardwareEncoder: String? {
        switch self {
        case .h264: "h264_videotoolbox"
        case .hevc: "hevc_videotoolbox"
        default: nil
        }
    }

    enum Control { case crf, legacy, profile, lossless }

    var control: Control {
        switch self {
        case .h264, .hevc, .av1, .vp9, .vp8: .crf
        case .mpeg4, .mpeg2, .mpeg1, .mjpeg, .wmv2, .flv1: .legacy
        case .prores, .dnxhr: .profile
        case .ffv1: .lossless
        }
    }

    var supports10Bit: Bool { [.hevc, .av1, .vp9, .prores, .dnxhr, .ffv1].contains(self) }
    /// Korszerű kodek: újrakódoláskor érdemes a forrás kodekjénél maradni.
    var isModern: Bool { [.h264, .hevc, .av1, .vp9, .prores, .dnxhr].contains(self) }
    /// Bitráta- és célméret-vezérlés értelmezhető-e.
    var supportsBitrate: Bool { control == .crf || (control == .legacy && self != .mjpeg) }

    func hasHardware(_ tools: FFTools) -> Bool {
        hardwareEncoder.map { tools.encoders.contains($0) } ?? false
    }

    func encoder(hardware: Bool, tools: FFTools, width: Int = 0, height: Int = 0) -> String? {
        let sw = softwareEncoders.first { tools.encoders.contains($0) }
        if let hw = hardwareEncoder, tools.encoders.contains(hw) {
            // A hardveres H.264 kódoló legfeljebb 4096×2304-ig használható.
            let fits = self != .h264 || (max(width, height) <= 4096 && min(width, height) <= 2304)
            if (hardware && fits) || sw == nil { return hw }
        }
        return sw
    }
}

// MARK: - Hangkodekek

enum ACodec: String, CaseIterable, Identifiable, Hashable {
    case aac, mp3, opus, vorbis, flac, alac, pcm, ac3, eac3, wma, mp2
    var id: String { rawValue }

    var title: String {
        switch self {
        case .aac: "AAC"
        case .mp3: "MP3"
        case .opus: "Opus"
        case .vorbis: "Vorbis"
        case .flac: L("FLAC (veszteségmentes)")
        case .alac: "Apple Lossless (ALAC)"
        case .pcm: L("PCM (tömörítetlen)")
        case .ac3: "Dolby Digital (AC-3)"
        case .eac3: "Dolby Digital Plus (E-AC-3)"
        case .wma: "Windows Media Audio"
        case .mp2: "MP2"
        }
    }

    var shortTitle: String {
        switch self {
        case .aac: "AAC"
        case .mp3: "MP3"
        case .opus: "Opus"
        case .vorbis: "Vorbis"
        case .flac: "FLAC"
        case .alac: "ALAC"
        case .pcm: "PCM"
        case .ac3: "AC-3"
        case .eac3: "E-AC-3"
        case .wma: "WMA"
        case .mp2: "MP2"
        }
    }

    func matches(probe: String) -> Bool {
        switch self {
        case .aac: probe == "aac"
        case .mp3: probe == "mp3"
        case .opus: probe == "opus"
        case .vorbis: probe == "vorbis"
        case .flac: probe == "flac"
        case .alac: probe == "alac"
        case .pcm: probe.hasPrefix("pcm_")
        case .ac3: probe == "ac3"
        case .eac3: probe == "eac3"
        case .wma: probe == "wmav2" || probe == "wmav1"
        case .mp2: probe == "mp2"
        }
    }

    var encoders: [String] {
        switch self {
        case .aac: ["aac_at", "aac"]
        case .mp3: ["libmp3lame"]
        case .opus: ["libopus"]
        case .vorbis: ["libvorbis", "vorbis"]
        case .flac: ["flac"]
        case .alac: ["alac"]
        case .pcm: ["pcm_s16le"]
        case .ac3: ["ac3"]
        case .eac3: ["eac3"]
        case .wma: ["wmav2"]
        case .mp2: ["mp2"]
        }
    }

    func encoder(_ tools: FFTools) -> String? { encoders.first { tools.encoders.contains($0) } }

    var isLossless: Bool { [.flac, .alac, .pcm].contains(self) }

    var maxChannels: Int {
        switch self {
        case .mp3, .wma, .mp2: 2
        case .vorbis: 2          // a beépített (kísérleti) kódoló csak sztereót tud megbízhatóan
        case .ac3, .eac3: 6
        default: 8
        }
    }

    /// Választható bitráták (kb/s, sztereóra értve).
    var bitrates: [Int] {
        switch self {
        case .aac: [64, 96, 128, 160, 192, 256, 320]
        case .mp3: [64, 96, 128, 160, 192, 224, 256, 320]
        case .opus: [32, 48, 64, 96, 128, 160, 192, 256]
        case .vorbis: [96, 128, 160, 192, 256, 320]
        case .ac3: [128, 192, 224, 256, 320, 384, 448, 640]
        case .eac3: [128, 192, 256, 384, 448, 640]
        case .wma: [64, 96, 128, 160, 192, 256, 320]
        case .mp2: [128, 192, 256, 320, 384]
        default: []
        }
    }

    /// Az a sztereó bitráta, amely fölött a formátum már nem ad hallható javulást.
    var transparentStereoKbps: Double {
        switch self {
        case .aac: 256
        case .mp3: 320
        case .opus: 192
        case .vorbis: 256
        case .ac3: 320
        case .eac3: 256
        case .wma: 256
        case .mp2: 384
        default: 0
        }
    }

    /// Azonos minőséghez szükséges relatív bitráta (AAC = 1).
    var efficiency: Double {
        switch self {
        case .opus: 0.8
        case .vorbis: 0.95
        case .aac: 1.0
        case .mp3: 1.3
        case .wma: 1.35
        case .eac3: 1.3
        case .ac3: 1.6
        case .mp2: 1.8
        default: 1.0
        }
    }

    static func sourceEfficiency(probe: String, profile: String?) -> Double {
        switch probe {
        case "opus": 0.8
        case "vorbis": 0.95
        case "aac": (profile ?? "").contains("HE") ? 0.6 : 1.0
        case "mp3": 1.3
        case "wmav2", "wmav1": 1.35
        case "wmapro": 1.1
        case "eac3": 1.3
        case "ac3": 1.6
        case "mp2": 1.8
        case "dts": 2.5
        case "amr_nb", "amr_wb": 0.5
        default: 1.2
        }
    }
}

// MARK: - Kimeneti formátumok

enum SubtitleSupport { case none, movText, matroska, webvtt }

struct OutputFormat: Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String
    let ext: String
    let kind: MediaKind
    var muxer = ""
    var videoCodecs: [VCodec] = []
    var audioCodecs: [ACodec] = []
    var copyVideo: Set<String> = []
    var copyAudio: Set<String> = []
    var subtitles: SubtitleSupport = .none
    var multiAudio = true
    var extraArgs: [String] = []
    var preferredLossless: ACodec?
    var pcmBigEndian = false
    var isGIF = false
    var supportsCover = false
    // Kép
    var utType: String?
    var imageLossy = false
    var imageAlpha = false
    var viaCwebp = false
    var maxDimension: Int?
    var squareSizes: [Int]?

    static func == (a: OutputFormat, b: OutputFormat) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var usesHvc1Tag: Bool { ["mp4", "mov"].contains(muxer) }
}

enum Formats {
    private static let pcmLE: Set<String> = ["pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le", "pcm_u8"]
    private static let pcmBE: Set<String> = ["pcm_s16be", "pcm_s24be", "pcm_s32be"]

    static let video: [OutputFormat] = [
        OutputFormat(id: "mp4", name: "MP4", detail: "A legszélesebb körben lejátszható", ext: "mp4", kind: .video,
                     muxer: "mp4", videoCodecs: [.h264, .hevc, .av1, .mpeg4], audioCodecs: [.aac, .ac3, .eac3, .mp3, .alac, .opus, .flac],
                     copyVideo: ["h264", "hevc", "av1", "mpeg4"], copyAudio: ["aac", "mp3", "ac3", "eac3", "alac"],
                     subtitles: .movText, extraArgs: ["-movflags", "+faststart"]),
        OutputFormat(id: "mov", name: "MOV", detail: "QuickTime – Apple-eszközök, vágóprogramok", ext: "mov", kind: .video,
                     muxer: "mov", videoCodecs: [.h264, .hevc, .prores, .dnxhr, .mjpeg, .mpeg4], audioCodecs: [.aac, .alac, .pcm, .ac3, .mp3],
                     copyVideo: ["h264", "hevc", "prores", "dnxhd", "mjpeg", "mpeg4", "dvvideo", "qtrle", "png"],
                     copyAudio: Set(["aac", "alac", "mp3", "ac3", "eac3"]).union(pcmLE).union(pcmBE),
                     subtitles: .movText, preferredLossless: .alac),
        OutputFormat(id: "mkv", name: "MKV", detail: "Matroska – szinte bármilyen sávot tárol", ext: "mkv", kind: .video,
                     muxer: "matroska", videoCodecs: [.h264, .hevc, .av1, .vp9, .vp8, .mpeg4, .mpeg2, .prores, .ffv1, .mjpeg],
                     audioCodecs: [.aac, .opus, .flac, .mp3, .ac3, .eac3, .alac, .pcm, .vorbis, .mp2],
                     copyVideo: ["h264", "hevc", "av1", "vp9", "vp8", "mpeg4", "mpeg2video", "mpeg1video", "prores", "mjpeg", "theora", "ffv1",
                                 "msmpeg4v3", "msmpeg4v2", "wmv1", "wmv2", "wmv3", "vc1", "dnxhd", "vvc", "huffyuv", "utvideo", "dvvideo", "flv1", "h263", "png"],
                     copyAudio: Set(["aac", "mp3", "opus", "vorbis", "flac", "alac", "ac3", "eac3", "dts", "truehd", "mp2", "wmav2", "wmav1", "wavpack", "tta"])
                        .union(pcmLE).union(pcmBE),
                     subtitles: .matroska, preferredLossless: .flac),
        OutputFormat(id: "webm", name: "WebM", detail: "Nyílt webes formátum (VP9 / AV1)", ext: "webm", kind: .video,
                     muxer: "webm", videoCodecs: [.vp9, .av1, .vp8], audioCodecs: [.opus, .vorbis],
                     copyVideo: ["vp9", "vp8", "av1"], copyAudio: ["opus", "vorbis"], subtitles: .webvtt),
        OutputFormat(id: "avi", name: "AVI", detail: "Régi lejátszókhoz", ext: "avi", kind: .video,
                     muxer: "avi", videoCodecs: [.mpeg4, .h264, .mjpeg], audioCodecs: [.mp3, .ac3, .pcm, .mp2],
                     copyVideo: ["mpeg4", "msmpeg4v3", "msmpeg4v2", "mjpeg", "dvvideo"], copyAudio: ["mp3", "ac3", "mp2", "pcm_s16le", "pcm_u8"]),
        OutputFormat(id: "m4v", name: "M4V", detail: "Apple-videó (iTunes, Apple TV)", ext: "m4v", kind: .video,
                     muxer: "mp4", videoCodecs: [.h264, .hevc], audioCodecs: [.aac, .ac3, .eac3, .alac],
                     copyVideo: ["h264", "hevc"], copyAudio: ["aac", "ac3", "eac3", "alac"],
                     subtitles: .movText, extraArgs: ["-movflags", "+faststart"]),
        OutputFormat(id: "ts", name: "MPEG-TS", detail: "Műsorszórás, streamelés", ext: "ts", kind: .video,
                     muxer: "mpegts", videoCodecs: [.h264, .hevc, .mpeg2], audioCodecs: [.aac, .ac3, .mp3, .mp2, .eac3],
                     copyVideo: ["h264", "hevc", "mpeg2video"], copyAudio: ["aac", "ac3", "eac3", "mp3", "mp2"]),
        OutputFormat(id: "mpg", name: "MPEG", detail: "MPEG-2 programfolyam (DVD-kompatibilis)", ext: "mpg", kind: .video,
                     muxer: "vob", videoCodecs: [.mpeg2, .mpeg1], audioCodecs: [.mp2, .ac3],
                     copyVideo: ["mpeg2video", "mpeg1video"], copyAudio: ["mp2", "ac3"]),
        OutputFormat(id: "flv", name: "FLV", detail: "Flash Video", ext: "flv", kind: .video,
                     muxer: "flv", videoCodecs: [.h264, .flv1], audioCodecs: [.aac, .mp3],
                     copyVideo: ["h264", "flv1"], copyAudio: ["aac", "mp3"], multiAudio: false),
        OutputFormat(id: "wmv", name: "WMV", detail: "Windows Media", ext: "wmv", kind: .video,
                     muxer: "asf", videoCodecs: [.wmv2], audioCodecs: [.wma],
                     copyVideo: ["wmv1", "wmv2", "wmv3", "vc1", "msmpeg4v3"], copyAudio: ["wmav1", "wmav2", "wmapro"], multiAudio: false),
        OutputFormat(id: "3gp", name: "3GP", detail: "Régi mobiltelefonokhoz", ext: "3gp", kind: .video,
                     muxer: "3gp", videoCodecs: [.h264, .mpeg4], audioCodecs: [.aac],
                     copyVideo: ["h264", "mpeg4", "h263"], copyAudio: ["aac", "amr_nb", "amr_wb"], multiAudio: false),
        OutputFormat(id: "gif", name: "GIF", detail: "Animált kép, hang nélkül", ext: "gif", kind: .video,
                     muxer: "gif", isGIF: true),
    ]

    static let audio: [OutputFormat] = [
        OutputFormat(id: "mp3", name: "MP3", detail: "Mindenhol lejátszható", ext: "mp3", kind: .audio,
                     muxer: "mp3", audioCodecs: [.mp3], copyAudio: ["mp3"], supportsCover: true),
        OutputFormat(id: "m4a", name: "M4A (AAC)", detail: "Jobb minőség kisebb méretben", ext: "m4a", kind: .audio,
                     muxer: "ipod", audioCodecs: [.aac], copyAudio: ["aac"], supportsCover: true),
        OutputFormat(id: "alac", name: "M4A (ALAC)", detail: "Apple veszteségmentes", ext: "m4a", kind: .audio,
                     muxer: "ipod", audioCodecs: [.alac], copyAudio: ["alac"], supportsCover: true),
        OutputFormat(id: "flac", name: "FLAC", detail: "Veszteségmentes tömörítés", ext: "flac", kind: .audio,
                     muxer: "flac", audioCodecs: [.flac], copyAudio: ["flac"], supportsCover: true),
        OutputFormat(id: "wav", name: "WAV", detail: "Tömörítetlen PCM", ext: "wav", kind: .audio,
                     muxer: "wav", audioCodecs: [.pcm], copyAudio: pcmLE),
        OutputFormat(id: "aiff", name: "AIFF", detail: "Tömörítetlen PCM (Apple)", ext: "aiff", kind: .audio,
                     muxer: "aiff", audioCodecs: [.pcm], copyAudio: pcmBE, pcmBigEndian: true),
        OutputFormat(id: "opus", name: "Opus", detail: "A leghatékonyabb veszteséges kodek", ext: "opus", kind: .audio,
                     muxer: "opus", audioCodecs: [.opus], copyAudio: ["opus"]),
        OutputFormat(id: "ogg", name: "OGG", detail: "Ogg konténer (Vorbis / Opus / FLAC)", ext: "ogg", kind: .audio,
                     muxer: "ogg", audioCodecs: [.vorbis, .opus, .flac], copyAudio: ["vorbis", "opus", "flac"]),
        OutputFormat(id: "aac", name: "AAC", detail: "Nyers AAC-folyam (ADTS)", ext: "aac", kind: .audio,
                     muxer: "adts", audioCodecs: [.aac], copyAudio: ["aac"]),
        OutputFormat(id: "ac3", name: "AC-3", detail: "Dolby Digital", ext: "ac3", kind: .audio,
                     muxer: "ac3", audioCodecs: [.ac3], copyAudio: ["ac3"]),
        OutputFormat(id: "wma", name: "WMA", detail: "Windows Media Audio", ext: "wma", kind: .audio,
                     muxer: "asf", audioCodecs: [.wma], copyAudio: ["wmav1", "wmav2"]),
        OutputFormat(id: "mp2", name: "MP2", detail: "MPEG Audio Layer II", ext: "mp2", kind: .audio,
                     muxer: "mp2", audioCodecs: [.mp2], copyAudio: ["mp2"]),
    ]

    static let image: [OutputFormat] = [
        OutputFormat(id: "jpg", name: "JPEG", detail: "Fényképekhez, mindenhol megnyitható", ext: "jpg", kind: .image,
                     utType: "public.jpeg", imageLossy: true),
        OutputFormat(id: "png", name: "PNG", detail: "Veszteségmentes, átlátszósággal", ext: "png", kind: .image,
                     utType: "public.png", imageAlpha: true),
        OutputFormat(id: "heic", name: "HEIC", detail: "Fele akkora, mint a JPEG (Apple)", ext: "heic", kind: .image,
                     utType: "public.heic", imageLossy: true, imageAlpha: true),
        OutputFormat(id: "webp", name: "WebP", detail: "Webre – veszteséges és veszteségmentes", ext: "webp", kind: .image,
                     imageLossy: true, imageAlpha: true, viaCwebp: true, maxDimension: 16383),
        OutputFormat(id: "avif", name: "AVIF", detail: "Korszerű, nagyon hatékony", ext: "avif", kind: .image,
                     utType: "public.avif", imageLossy: true, imageAlpha: true),
        OutputFormat(id: "tiff", name: "TIFF", detail: "Veszteségmentes, nyomdai munkához", ext: "tiff", kind: .image,
                     utType: "public.tiff", imageAlpha: true),
        OutputFormat(id: "gifimg", name: "GIF", detail: "256 szín", ext: "gif", kind: .image,
                     utType: "com.compuserve.gif", imageAlpha: true),
        OutputFormat(id: "bmp", name: "BMP", detail: "Tömörítetlen Windows-bitkép", ext: "bmp", kind: .image,
                     utType: "com.microsoft.bmp"),
        OutputFormat(id: "jp2", name: "JPEG 2000", detail: "Archiváláshoz", ext: "jp2", kind: .image,
                     utType: "public.jpeg-2000", imageLossy: true, imageAlpha: true),
        OutputFormat(id: "tga", name: "TGA", detail: "Targa", ext: "tga", kind: .image,
                     utType: "com.truevision.tga-image", imageAlpha: true),
        OutputFormat(id: "psd", name: "PSD", detail: "Photoshop-dokumentum", ext: "psd", kind: .image,
                     utType: "com.adobe.photoshop-image", imageAlpha: true),
        OutputFormat(id: "pdf", name: "PDF", detail: "Egyoldalas dokumentum", ext: "pdf", kind: .image,
                     utType: "com.adobe.pdf", imageAlpha: true),
        OutputFormat(id: "exr", name: "OpenEXR", detail: "HDR, utómunkához", ext: "exr", kind: .image,
                     utType: "com.ilm.openexr-image", imageAlpha: true),
        OutputFormat(id: "ico", name: "ICO", detail: "Windows-ikon (több méret, max. 256 px)", ext: "ico", kind: .image,
                     utType: "com.microsoft.ico", imageAlpha: true, squareSizes: [16, 32, 48, 64, 128, 256]),
        OutputFormat(id: "icns", name: "ICNS", detail: "macOS-ikon (több méret, max. 1024 px)", ext: "icns", kind: .image,
                     utType: "com.apple.icns", imageAlpha: true, squareSizes: [16, 32, 64, 128, 256, 512, 1024]),
    ]

    static let all = video + audio + image

    static func byID(_ id: String) -> OutputFormat? { all.first { $0.id == id } }

    private static let writableImageTypes: Set<String> = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])

    static func isAvailable(_ f: OutputFormat, tools: FFTools) -> Bool {
        switch f.kind {
        case .image:
            if f.viaCwebp { return tools.cwebp != nil }
            return f.utType.map { writableImageTypes.contains($0) } ?? false
        case .audio:
            return tools.muxers.contains(f.muxer) && f.audioCodecs.contains { $0.encoder(tools) != nil }
        case .video:
            if f.isGIF { return tools.encoders.contains("gif") }
            return tools.muxers.contains(f.muxer) && f.videoCodecs.contains { $0.encoder(hardware: true, tools: tools) != nil }
        }
    }

    private static var cache: [MediaKind: [OutputFormat]] = [:]
    private static let cacheLock = NSLock()

    static func available(_ kind: MediaKind, tools: FFTools = .shared) -> [OutputFormat] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let c = cache[kind] { return c }
        let list: [OutputFormat]
        switch kind {
        case .video: list = video.filter { isAvailable($0, tools: tools) }
        case .audio: list = audio.filter { isAvailable($0, tools: tools) }
        case .image: list = image.filter { isAvailable($0, tools: tools) }
        }
        cache[kind] = list
        return list
    }

    /// Az adott forrásból előállítható kimenettípusok.
    static func targetKinds(for info: MediaInfo) -> [MediaKind] {
        switch info.kind {
        case .video: info.audio.isEmpty ? [.video, .image] : [.video, .audio, .image]
        case .audio: [.audio]
        case .image: [.image]
        }
    }

    static func availableVideoCodecs(_ f: OutputFormat, tools: FFTools = .shared) -> [VCodec] {
        f.videoCodecs.filter { $0.encoder(hardware: true, tools: tools) != nil }
    }

    static func availableAudioCodecs(_ f: OutputFormat, tools: FFTools = .shared) -> [ACodec] {
        let list = f.audioCodecs.filter { $0.encoder(tools) != nil }
        // A beépített Vorbis-kódoló kísérleti: ha csak az van, a többi kodek kerül előre.
        let experimental = list.filter { $0.encoder(tools) == "vorbis" }
        return list.filter { $0.encoder(tools) != "vorbis" } + experimental
    }
}
