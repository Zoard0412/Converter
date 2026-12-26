import Foundation

enum QualityMode: String, CaseIterable, Identifiable {
    case source, constant, bitrate, targetSize
    var id: String { rawValue }
    var title: String {
        switch self {
        case .source: L("Eredeti megőrzése")
        case .constant: L("Állandó minőség")
        case .bitrate: L("Átlagos bitráta")
        case .targetSize: L("Célméret")
        }
    }
}

enum SpeedPreset: String, CaseIterable, Identifiable {
    case quality, balanced, fast
    var id: String { rawValue }
    var title: String {
        switch self {
        case .quality: L("Lassú – jobb tömörítés")
        case .balanced: L("Kiegyensúlyozott")
        case .fast: L("Gyors – nagyobb fájl")
        }
    }
}

enum ImageResizeMode: String, CaseIterable, Identifiable {
    case none, percent, longEdge, box
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: L("Eredeti méret")
        case .percent: L("Százalék")
        case .longEdge: L("Hosszabb oldal")
        case .box: L("Befoglaló méret")
        }
    }
}

/// Egy fájl összes konvertálási beállítása. Az alapértékek a forrás tulajdonságait őrzik meg.
struct ConversionSettings: Hashable {
    var formatID: String

    // Videó
    var videoCodec: VCodec?                 // nil = automatikus
    var qualityMode: QualityMode = .source
    var qualityPercent: Double = 70
    var videoBitrateKbps: Double = 5000
    var targetSizeMB: Double = 25
    var resolution: Int = 0                 // 0 = eredeti, -1 = egyéni, egyébként a rövidebb oldal
    var customWidth: Int = 1280
    var customHeight: Int = 720
    var fps: Double = 0                     // 0 = eredeti
    var speed: SpeedPreset = .balanced
    var hardware = true

    // Hang
    var audioCodec: ACodec?                 // nil = automatikus
    var audioBitrateKbps: Int = 0           // 0 = automatikus
    var audioChannels: Int = 0              // 0 = eredeti
    var audioSampleRate: Int = 0            // 0 = eredeti
    var audioBitDepth: Int = 0              // 0 = automatikus (veszteségmentes formátumoknál)
    var audioTrack: Int = -1                // -1 = összes sáv
    var removeAudio = false

    // Vágás
    var trimEnabled = false
    var trimStart: Double = 0
    var trimEnd: Double = 0
    var trimExact = false                   // képkockapontos vágás újrakódolással

    // Kép
    var imageQuality: Double = 0            // 0 = automatikus
    var imageLossless: Int = -1             // WebP: -1 = automatikus, 0 = veszteséges, 1 = veszteségmentes
    var resizeMode: ImageResizeMode = .none
    var resizePercent: Double = 50
    var resizeWidth: Int = 1920
    var resizeHeight: Int = 1080
    var frameTime: Double = 0               // videóból kép: a kivágandó képkocka ideje

    // Egyéb
    var keepMetadata = true
    var keepSubtitles = true

    init(formatID: String) { self.formatID = formatID }

    var format: OutputFormat { Formats.byID(formatID) ?? Formats.video[0] }

    /// A fájlfüggő mezők (vágás, képkocka-idő, hangsáv) megtartásával átveszi egy másik fájl beállításait.
    func applying(to other: ConversionSettings) -> ConversionSettings {
        var s = self
        s.trimEnabled = other.trimEnabled
        s.trimStart = other.trimStart
        s.trimEnd = other.trimEnd
        s.trimExact = other.trimExact
        s.frameTime = other.frameTime
        s.audioTrack = other.audioTrack
        return s
    }

    /// Formátumváltáskor a már nem értelmezhető választásokat visszaállítja.
    mutating func normalize(for info: MediaInfo, tools: FFTools = .shared) {
        let f = format
        if let c = videoCodec, !Formats.availableVideoCodecs(f, tools: tools).contains(c) { videoCodec = nil }
        if let c = audioCodec, !Formats.availableAudioCodecs(f, tools: tools).contains(c) { audioCodec = nil }
        if audioBitrateKbps > 0 {
            let codec = audioCodec ?? Formats.availableAudioCodecs(f, tools: tools).first
            if let codec, !codec.bitrates.isEmpty, !codec.bitrates.contains(audioBitrateKbps) {
                audioBitrateKbps = codec.bitrates.min { abs($0 - audioBitrateKbps) < abs($1 - audioBitrateKbps) } ?? 0
            }
        }
        if let c = videoCodec, !c.supportsBitrate, qualityMode == .bitrate || qualityMode == .targetSize { qualityMode = .source }
        // A forrásnál nem kisebb célértékek „eredeti”-nek számítanak.
        if let v = info.video.first {
            if resolution > 0, min(v.width, v.height) <= resolution { resolution = 0 }
            if fps > 0, v.fps > 0, fps > v.fps - 0.5 { fps = 0 }
        }
        let track = info.audio.first { $0.index == audioTrack } ?? info.audio.first
        if let a = track {
            if audioChannels > 0, audioChannels >= a.channels { audioChannels = 0 }
            if audioSampleRate > 0, audioSampleRate >= a.sampleRate { audioSampleRate = 0 }
        }
        if audioTrack >= 0, !info.audio.contains(where: { $0.index == audioTrack }) { audioTrack = -1 }
        if info.duration > 0 {
            if trimEnd <= 0 || trimEnd > info.duration { trimEnd = info.duration }
            trimStart = clamp(trimStart, 0, max(trimEnd - 0.1, 0))
            frameTime = clamp(frameTime, 0, info.duration)
        }
    }

    /// A formátum kiválasztásakor érvényesülő, formátumfüggő alapértékek.
    mutating func applyFormatDefaults(for info: MediaInfo) {
        let f = format
        if f.isGIF, let v = info.video.first {
            // A GIF nagyon rosszul tömörít: alapból kisebb felbontás és képkockasebesség.
            if resolution == 0, min(v.width, v.height) > 480 { resolution = 480 }
            if fps == 0, v.fps > 15.5 { fps = 15 }
            if qualityMode == .bitrate || qualityMode == .targetSize { qualityMode = .source }
        }
    }
}

/// Gyors beállítások a „lebutított” változatokhoz.
enum QuickPreset: String, CaseIterable, Identifiable {
    case original, high, medium, small, tiny
    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: L("Eredeti minőség")
        case .high: L("Jó minőség, kisebb fájl")
        case .medium: L("Közepes (legfeljebb 1080p)")
        case .small: L("Kis fájl (720p)")
        case .tiny: L("Nagyon kicsi (480p)")
        }
    }

    func apply(to s: inout ConversionSettings, info: MediaInfo) {
        let format = s.format
        // Mindig tiszta lapról indul, a formátum és a fájlfüggő mezők megtartásával.
        var fresh = ConversionSettings(formatID: s.formatID).applying(to: s)
        fresh.hardware = s.hardware
        switch format.kind {
        case .video:
            switch self {
            case .original: break
            case .high: fresh.qualityMode = .constant; fresh.qualityPercent = 72
            case .medium: fresh.qualityMode = .constant; fresh.qualityPercent = 62; fresh.resolution = 1080; fresh.audioBitrateKbps = 160
            case .small: fresh.qualityMode = .constant; fresh.qualityPercent = 52; fresh.resolution = 720; fresh.audioBitrateKbps = 128
            case .tiny: fresh.qualityMode = .constant; fresh.qualityPercent = 40; fresh.resolution = 480; fresh.audioBitrateKbps = 96
                if (info.video.first?.fps ?? 0) > 31 { fresh.fps = 30 }
            }
            if let v = info.video.first, fresh.resolution > 0, min(v.width, v.height) <= fresh.resolution { fresh.resolution = 0 }
            if format.isGIF {
                fresh.applyFormatDefaults(for: info)
                switch self {
                case .original: break
                case .high: fresh.qualityPercent = 80
                case .medium: fresh.resolution = 360
                case .small: fresh.resolution = 240; fresh.fps = 12
                case .tiny: fresh.resolution = 240; fresh.fps = 8
                }
                fresh.qualityMode = self == .original ? .source : .constant
                fresh.audioBitrateKbps = 0
            }
        case .audio:
            switch self {
            case .original: break
            case .high: fresh.audioBitrateKbps = 192
            case .medium: fresh.audioBitrateKbps = 128
            case .small: fresh.audioBitrateKbps = 96
            case .tiny: fresh.audioBitrateKbps = 64; fresh.audioChannels = 1
            }
        case .image:
            switch self {
            case .original: break
            case .high: fresh.imageQuality = 85
            case .medium: fresh.imageQuality = 75; fresh.resizeMode = .longEdge; fresh.resizeWidth = 2560
            case .small: fresh.imageQuality = 65; fresh.resizeMode = .longEdge; fresh.resizeWidth = 1600
            case .tiny: fresh.imageQuality = 50; fresh.resizeMode = .longEdge; fresh.resizeWidth = 1024
            }
            if self != .original, format.id == "webp" { fresh.imageLossless = 0 }
        }
        fresh.normalize(for: info)
        s = fresh
    }
}
