import Foundation

enum Precision { case exact, sampled, rough }

struct SizeEstimate: Equatable {
    var bytes: Int64 = 0
    var precision: Precision = .rough
}

/// Leírja, hogyan lehet a kódolás egy rövid szakaszát lefuttatni a méretbecslés pontosításához.
struct SampleSpec {
    var makeArgs: (_ start: Double, _ length: Double, _ output: URL) -> [String]
    var fileExtension: String
    /// A mintavételtől független rész bájtban (hang, konténer).
    var fixedBytes: Double
    /// Egy kulcsképkocka többletköltsége átlagos képkockákban mérve (0: nincs torzítás).
    var keyframeWeight: Double
    var fps: Double
    /// Relatív számítási igény a forrás egy másodpercére.
    var costPerSecond: Double
    var overheadFactor: Double
    var clipStart: Double
    var clipDuration: Double
}

/// Másolásos vágásnál a kimenet a kezdőpont előtti kulcsképkockától indul; ennek helyét külön mérjük ki.
struct CopyTrimSpec {
    var url: URL
    var streamIndex: Int
    var start: Double
    var bytesPerSecond: Double
    /// A durva becslésben már beszámított többlet másodpercben.
    var assumedExtra: Double
}

struct ConversionPlan {
    var passes: [[String]] = []
    var copyTrim: CopyTrimSpec?
    var outputDuration: Double = 0
    var videoSummary: String?
    var audioSummary: String?
    var notes: [String] = []
    var estimate = SizeEstimate()
    var sample: SampleSpec?
    var videoCopied = false
    var audioCopied = false
    var outputWidth = 0
    var outputHeight = 0
    /// Feliratot vagy borítót is tartalmaz – hiba esetén ezek nélkül újrapróbálható.
    var hasExtras = false
    /// Nem hajtható végre (pl. nincs megfelelő sáv vagy kódoló); az ok a megjegyzések között áll.
    var blocked = false
    /// Teljesen veszteségmentes (csak sávmásolás).
    var isRemux: Bool { videoCopied && (audioCopied || audioSummary == nil) }
}

private struct VideoRate {
    var args: [String] = []
    var expectedBitrate: Double?
    var cap: Double?
    var qualityPercent: Double?
    var twoPass = false
    var label = ""
    var applicable = true
    /// A kódoló a megadott bitrátánál kevesebbet is felhasználhat (egyszerű tartalomnál).
    var upperBound = false
}

private struct AudioPlanned {
    var args: [String] = []
    var bytesPerSecond: Double = 0
    var rough = false
    var summary = ""
    var copied = false
}

enum Planner {
    // MARK: - Minőség → kódolóparaméter

    /// A 0–100-as minőségskála leképezése az x264 CRF-skálájára (100 → 12, 85 → 17, 70 → 22, 50 → 29).
    static func crf264(_ q: Double) -> Double { 12 + (100 - clamp(q, 1, 100)) * 0.34 }

    static func crf(encoder: String, quality q: Double) -> Int {
        let base = crf264(q)
        switch encoder {
        case "libx265": return Int(clamp(base + 4, 0, 51).rounded())
        case "libvpx-vp9": return Int(clamp(base * 1.3 + 1, 0, 63).rounded())
        case "libsvtav1": return Int(clamp(base * 1.3 + 4, 1, 63).rounded())
        case "libvpx": return Int(clamp(base * 1.2, 4, 63).rounded())
        default: return Int(clamp(base, 0, 51).rounded())
        }
    }

    static func qscale(_ q: Double) -> Int {
        Int(clamp(2 + pow((100 - clamp(q, 1, 100)) / 100, 1.4) * 24, 1, 31).rounded())
    }

    static func vtQuality(_ q: Double) -> Int { Int(clamp(q * 0.85 + 5, 1, 100).rounded()) }

    /// A „vizuálisan veszteségmentes” horgony a minőségskálán.
    static let transparentQuality = 85.0

    // MARK: - Kodekhatékonyság

    /// Azonos minőséghez szükséges relatív bitráta (x264 = 1). nil: veszteségmentes vagy ismeretlen.
    static func sourceFactor(_ codec: String) -> Double? {
        switch codec {
        case "h264": 1.0
        case "hevc": 0.65
        case "av1": 0.55
        case "vvc": 0.45
        case "vp9": 0.68
        case "vp8": 1.15
        case "mpeg4", "msmpeg4v3", "msmpeg4v2", "msmpeg4v1": 1.9
        case "mpeg2video": 2.6
        case "mpeg1video": 3.0
        case "wmv1", "wmv2", "flv1", "h263": 2.3
        case "wmv3", "vc1": 1.3
        case "theora": 1.8
        case "rv40", "rv30": 1.5
        case "mjpeg", "dvvideo", "jpeg2000": 9
        case "prores", "dnxhd", "cfhd": 8
        default: nil
        }
    }

    static func encoderFactor(_ encoder: String) -> Double {
        switch encoder {
        case "libx264": 1.0
        case "h264_videotoolbox": 1.35
        case "libx265": 0.65
        case "hevc_videotoolbox": 0.85
        case "libsvtav1": 0.55
        case "libvpx-vp9": 0.68
        case "libvpx": 1.2
        case "mpeg4": 2.0
        case "mpeg2video": 2.7
        case "mpeg1video": 3.2
        case "wmv2", "flv": 2.4
        default: 1.0
        }
    }

    /// Tapasztalati modell: az x264 várható bitrátája adott CRF mellett, átlagos tartalomra.
    static func x264Model(crf: Double, pixels: Double, fps: Double) -> Double {
        let ref = 4.5e6                                    // 1080p30, CRF 23
        let res = pow(max(pixels, 1) / 2_073_600, 0.75)
        let rate = pow(max(fps, 1) / 30, 0.6)
        return ref * res * rate * pow(2, (23 - crf) / 6)
    }

    static func encoderCost(_ encoder: String, speed: SpeedPreset) -> Double {
        let s: Double = speed == .quality ? 2.5 : (speed == .fast ? 0.4 : 1)
        switch encoder {
        case "libx264": return 1.0 * s
        case "libx265": return 4.0 * s
        case "libvpx-vp9": return 5.0 * s
        case "libsvtav1": return 3.0 * s
        case "libvpx": return 2.0 * s
        case "h264_videotoolbox", "hevc_videotoolbox": return 0.3
        default: return 0.5
        }
    }

    private static func bps(_ v: Double) -> String { "\(Int(v.rounded()))" }
    private static func secs(_ v: Double) -> String { String(format: "%.3f", v) }

    // MARK: - Geometria

    struct Geometry {
        var width: Int
        var height: Int
        var userScaled: Bool
        var note: String?
    }

    static func geometry(src: VideoStream, settings s: ConversionSettings, codec: VCodec?, isGIF: Bool) -> Geometry {
        var w = Double(src.width), h = Double(src.height)
        var userScaled = false
        var note: String?
        if s.resolution == -1 {
            let k = min(Double(clamp(s.customWidth, 16, 16384)) / w, Double(clamp(s.customHeight, 16, 16384)) / h)
            if abs(k - 1) > 0.001 { w *= k; h *= k; userScaled = true }
        } else if s.resolution > 0 {
            let short = min(w, h)
            if short > Double(s.resolution) + 0.5 {
                let k = Double(s.resolution) / short
                w *= k; h *= k; userScaled = true
            }
        }
        if codec == .mpeg2 || codec == .mpeg1 {
            let k = min(1920 / w, 1088 / h)
            if k < 1 { w *= k; h *= k; note = L("Az MPEG-1/2 legfeljebb 1920×1080-as lehet, ezért a kép kisebb lesz.") }
        }
        var wi = Int(w.rounded()), hi = Int(h.rounded())
        if !isGIF, codec != .ffv1 {
            wi = max(2, wi / 2 * 2)
            hi = max(2, hi / 2 * 2)
        }
        return Geometry(width: max(wi, 1), height: max(hi, 1), userScaled: userScaled, note: note)
    }

    static let standardRates: [Double] = [24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 50, 60000.0 / 1001, 60]

    // MARK: - Videokodek választása

    static func chooseVideoCodec(src: VideoStream, format: OutputFormat, settings s: ConversionSettings, tools: FFTools) -> VCodec? {
        let avail = Formats.availableVideoCodecs(format, tools: tools)
        if let c = s.videoCodec, avail.contains(c) { return c }
        if format.copyVideo.contains(src.codec),
           let same = avail.first(where: { $0.isModern && $0.probeNames.contains(src.codec) }) { return same }
        if src.bitDepth > 8 || src.isHDR,
           let deep = avail.first(where: { [.hevc, .av1, .vp9].contains($0) }) { return deep }
        return avail.first
    }

    // MARK: - Videó sebességvezérlés

    private static func videoRate(codec: VCodec, encoder: String, src: VideoStream, s: ConversionSettings,
                                  width: Int, height: Int, fps: Double, duration: Double, audioBytes: Double,
                                  format: OutputFormat) -> VideoRate {
        var r = VideoRate()
        let pixels = Double(width * height)
        let rate = fps > 0 ? fps : 30
        let srcPixels = Double(max(src.width * src.height, 1))
        let srcRate = src.fps > 0 ? src.fps : rate
        let dstFactor = encoderFactor(encoder)
        let scaleAdj = pow(pixels / srcPixels, 0.75) * pow(rate / srcRate, 0.6)
        let minBR = max(pixels * rate * 0.004 * dstFactor, 80_000)
        let maxBR = pixels * rate * 1.0 * dstFactor

        // A forrással egyenértékű bitráta a célkodekben, kis ráhagyással az újrakódolás miatt.
        var eq: Double?
        if let b = src.bitrate, b > 0, let sf = sourceFactor(src.codec) {
            eq = clamp(b / sf * dstFactor * scaleAdj * 1.15, minBR, maxBR)
        }

        var mode = s.qualityMode
        if !codec.supportsBitrate, mode == .bitrate || mode == .targetSize { mode = .source; r.applicable = false }

        func targetBitrate() -> Double {
            if mode == .bitrate { return clamp(s.videoBitrateKbps, 50, 2_000_000) * 1000 }
            let total = clamp(s.targetSizeMB, 0.01, 10_000_000) * 1_000_000 * 8 * (encoder == "libsvtav1" ? 0.95 : 0.975)
            let available = total - audioBytes * 8
            return clamp(duration > 0 ? available / duration : available, 50_000, 2e9)
        }

        switch codec.control {
        case .crf:
            let isVT = encoder.hasSuffix("_videotoolbox")
            switch mode {
            case .source:
                if isVT {
                    if let eq {
                        r.args = ["-b:v", bps(eq)]
                        r.expectedBitrate = eq
                        r.upperBound = true
                        r.label = "≈ " + Fmt.bitrate(eq) + " " + L("(a forrással egyenértékű)")
                    } else {
                        r.args = ["-q:v", "\(vtQuality(transparentQuality))"]
                        r.qualityPercent = transparentQuality
                        r.label = L("vizuálisan veszteségmentes")
                    }
                } else {
                    r.args = crfArgs(encoder: encoder, quality: transparentQuality, cap: eq, pixels: pixels, fps: rate)
                    r.qualityPercent = transparentQuality
                    r.cap = eq
                    r.label = L("vizuálisan veszteségmentes (CRF {1})", crf(encoder: encoder, quality: transparentQuality))
                }
            case .constant:
                if isVT {
                    r.args = ["-q:v", "\(vtQuality(s.qualityPercent))"]
                    r.label = L("állandó minőség {1}%", Int(s.qualityPercent))
                } else {
                    r.args = crfArgs(encoder: encoder, quality: s.qualityPercent, cap: nil, pixels: pixels, fps: rate)
                    r.label = L("állandó minőség {1}% (CRF {2})", Int(s.qualityPercent), crf(encoder: encoder, quality: s.qualityPercent))
                }
                r.qualityPercent = s.qualityPercent
            case .bitrate, .targetSize:
                let b = targetBitrate()
                r.args = ["-b:v", bps(b)]
                r.expectedBitrate = b
                r.label = Fmt.bitrate(b)
                if mode == .targetSize {
                    r.twoPass = ["libx264", "libx265", "libvpx-vp9", "libvpx", "libsvtav1"].contains(encoder)
                    r.label += r.twoPass ? " " + L("(kétmenetes)") : ""
                    if isVT { r.args += ["-maxrate", bps(b * 1.25)] }
                }
            }
        case .legacy:
            if codec == .mjpeg {
                let q = mode == .constant ? s.qualityPercent : 92
                r.args = ["-q:v", "\(qscale(q))"]
                r.qualityPercent = q
                r.label = mode == .constant ? L("állandó minőség {1}%", Int(q)) : L("legjobb minőség")
            } else {
                switch mode {
                case .source:
                    if let eq {
                        r.args = ["-b:v", bps(eq)]
                        r.expectedBitrate = eq
                        r.upperBound = true
                        r.label = "≈ " + Fmt.bitrate(eq) + " " + L("(a forrással egyenértékű)")
                    } else {
                        r.args = ["-q:v", "3"]
                        r.qualityPercent = transparentQuality
                        r.label = L("legjobb minőség")
                    }
                case .constant:
                    r.args = ["-q:v", "\(qscale(s.qualityPercent))"]
                    r.qualityPercent = s.qualityPercent
                    r.label = L("állandó minőség {1}%", Int(s.qualityPercent))
                case .bitrate, .targetSize:
                    let b = targetBitrate()
                    r.args = ["-b:v", bps(b)]
                    r.expectedBitrate = b
                    r.label = Fmt.bitrate(b)
                    if mode == .targetSize, codec == .mpeg4 || codec == .mpeg2 {
                        r.twoPass = true
                        r.label += " " + L("(kétmenetes)")
                    }
                }
            }
        case .profile:
            let q = mode == .constant ? s.qualityPercent : 95
            if codec == .prores {
                let alpha = src.hasAlpha
                var idx = 0, name = "422 Proxy", bpp = 0.72
                if alpha { idx = 4; name = "4444"; bpp = 5.3 }
                else if q >= 90 { idx = 3; name = "422 HQ"; bpp = 3.54 }
                else if q >= 70 { idx = 2; name = "422"; bpp = 2.36 }
                else if q >= 45 { idx = 1; name = "422 LT"; bpp = 1.64 }
                r.args = ["-profile:v", "\(idx)", "-vendor", "apl0", "-pix_fmt", alpha ? "yuva444p10le" : "yuv422p10le"]
                r.expectedBitrate = pixels * rate * bpp * pow(2_073_600 / max(pixels, 1), 0.2)
                r.upperBound = true
                r.label = "ProRes \(name)"
            } else {
                let deep = src.bitDepth > 8
                var profile = "dnxhr_lb", name = "LB", bpp = 0.72, pix = "yuv422p"
                if q >= 85, deep { profile = "dnxhr_hqx"; name = "HQX (10 bit)"; bpp = 3.54; pix = "yuv422p10le" }
                else if q >= 85 { profile = "dnxhr_hq"; name = "HQ"; bpp = 3.54 }
                else if q >= 55 { profile = "dnxhr_sq"; name = "SQ"; bpp = 2.33 }
                r.args = ["-profile:v", profile, "-pix_fmt", pix]
                r.expectedBitrate = pixels * rate * bpp
                r.label = "DNxHR \(name)"
            }
        case .lossless:
            r.args = ["-level", "3"]
            r.label = L("veszteségmentes")
        }
        return r
    }

    private static func crfArgs(encoder: String, quality: Double, cap: Double?, pixels: Double, fps: Double) -> [String] {
        let value = "\(crf(encoder: encoder, quality: quality))"
        switch encoder {
        case "libvpx-vp9":
            return ["-crf", value, "-b:v", cap.map { bps($0) } ?? "0"]
        case "libvpx":
            return ["-crf", value, "-b:v", bps(cap ?? pixels * fps * 0.25)]
        case "libsvtav1":
            if let cap { return ["-crf", value, "-svtav1-params", "mbr=\(Int(cap / 1000))"] }
            return ["-crf", value]
        default:
            if let cap { return ["-crf", value, "-maxrate", bps(cap), "-bufsize", bps(cap * 2)] }
            return ["-crf", value]
        }
    }

    private static func encoderBaseArgs(codec: VCodec, encoder: String, src: VideoStream, s: ConversionSettings,
                                        format: OutputFormat) -> [String] {
        let deep = src.bitDepth > 8
        var a = ["-c:v", encoder]
        switch encoder {
        case "libx264":
            a += ["-preset", s.speed == .quality ? "slow" : s.speed == .fast ? "veryfast" : "medium", "-pix_fmt", "yuv420p"]
        case "libx265":
            a += ["-preset", s.speed == .quality ? "slow" : s.speed == .fast ? "veryfast" : "medium",
                  "-pix_fmt", deep ? "yuv420p10le" : "yuv420p"]
            if format.usesHvc1Tag { a += ["-tag:v", "hvc1"] }
        case "h264_videotoolbox":
            a += ["-profile:v", "high", "-pix_fmt", "yuv420p", "-allow_sw", "1"]
        case "hevc_videotoolbox":
            a += ["-profile:v", deep ? "main10" : "main", "-pix_fmt", deep ? "p010le" : "yuv420p", "-allow_sw", "1"]
            if format.usesHvc1Tag { a += ["-tag:v", "hvc1"] }
        case "libvpx-vp9":
            a += ["-row-mt", "1", "-deadline", "good", "-cpu-used", s.speed == .quality ? "1" : s.speed == .fast ? "4" : "2",
                  "-pix_fmt", deep ? "yuv420p10le" : "yuv420p"]
        case "libvpx":
            a += ["-deadline", "good", "-cpu-used", s.speed == .quality ? "1" : s.speed == .fast ? "4" : "2", "-pix_fmt", "yuv420p"]
        case "libsvtav1":
            a += ["-preset", s.speed == .quality ? "4" : s.speed == .fast ? "9" : "6", "-pix_fmt", deep ? "yuv420p10le" : "yuv420p"]
        case "mpeg4":
            a += ["-pix_fmt", "yuv420p"]
            if format.muxer == "avi" { a += ["-vtag", "xvid"] }
        case "mjpeg":
            a += ["-pix_fmt", "yuvj420p"]
        case "prores_ks", "prores", "dnxhd", "ffv1":
            break
        default:
            a += ["-pix_fmt", "yuv420p"]
        }
        return a
    }

    // MARK: - Hang

    private static func standardStep(_ codec: ACodec, atLeast kbps: Double, channels: Int) -> Int {
        let scale: Double = channels <= 1 ? 0.5 : channels == 2 ? 1 : channels <= 6 ? 2 : 2.5
        var steps = codec.bitrates.map { Double($0) }
        if channels > 2 { steps += steps.map { $0 * scale } }
        steps.sort()
        let limit = maxBitrate(codec, channels: channels)
        let pick = steps.first { $0 >= kbps - 0.5 } ?? steps.last ?? kbps
        return Int(min(pick, limit))
    }

    private static func maxBitrate(_ codec: ACodec, channels: Int) -> Double {
        switch codec {
        case .mp3: 320
        case .ac3: 640
        case .eac3: channels > 2 ? 1024 : 640
        case .aac: channels <= 1 ? 256 : channels == 2 ? 320 : 640
        case .opus: channels <= 2 ? 256 : 510
        case .wma: 320
        case .mp2: 384
        case .vorbis: 320
        default: 100_000
        }
    }

    static func autoAudioBitrate(codec: ACodec, src: AudioStream, channels: Int) -> Int {
        let chFactor: Double = channels <= 1 ? 0.55 : channels == 2 ? 1 : channels <= 6 ? 2.0 : 2.5
        let transparent = codec.transparentStereoKbps * chFactor
        var target = transparent
        if !src.isLossless, let b = src.bitrate, b > 0 {
            let srcEff = ACodec.sourceEfficiency(probe: src.codec, profile: src.profile)
            let srcCh: Double = src.channels <= 1 ? 0.55 : src.channels == 2 ? 1 : src.channels <= 6 ? 2.0 : 2.5
            let need = b / 1000 / srcEff * codec.efficiency * 1.15 * (chFactor / srcCh)
            target = min(transparent, max(need, 48 * chFactor))
        }
        return standardStep(codec, atLeast: target, channels: channels)
    }

    private static func pcmEncoder(bits: Int, float: Bool, bigEndian: Bool) -> (name: String, bits: Int) {
        if bits > 24 {
            if bigEndian { return ("pcm_s32be", 32) }
            return float ? ("pcm_f32le", 32) : ("pcm_s32le", 32)
        }
        if bits > 16 { return (bigEndian ? "pcm_s24be" : "pcm_s24le", 24) }
        return (bigEndian ? "pcm_s16be" : "pcm_s16le", 16)
    }

    /// Az újrakódoláshoz használt hangkodek (ha a sáv nem másolható).
    static func chooseAudioCodec(src: AudioStream, format: OutputFormat, settings s: ConversionSettings, tools: FFTools) -> ACodec? {
        let avail = Formats.availableAudioCodecs(format, tools: tools)
        if let c = s.audioCodec, avail.contains(c) { return c }
        if format.copyAudio.contains(src.codec), let same = avail.first(where: { $0.matches(probe: src.codec) }) { return same }
        if src.isLossless, let l = format.preferredLossless, avail.contains(l) { return l }
        return avail.first
    }

    private static func planAudio(src: AudioStream, outIndex i: Int, format: OutputFormat, s: ConversionSettings,
                                  tools: FFTools) -> AudioPlanned? {
        var out = AudioPlanned()

        let wantsChannels = s.audioChannels > 0 && s.audioChannels != src.channels
        let wantsRate = s.audioSampleRate > 0 && s.audioSampleRate != src.sampleRate
        let wantsChange = s.audioBitrateKbps > 0 || wantsChannels || wantsRate || s.audioBitDepth > 0
        let explicitMatches = s.audioCodec.map { $0.matches(probe: src.codec) } ?? true

        if format.copyAudio.contains(src.codec), explicitMatches, !wantsChange {
            out.args = ["-c:a:\(i)", "copy"]
            out.copied = true
            if let b = src.bitrate {
                out.bytesPerSecond = b / 8
            } else {
                out.bytesPerSecond = Double(src.channels) * 64_000 / 8
                out.rough = true
            }
            out.summary = L("{1} – másolás (veszteségmentes)", CodecNames.audio(src.codec))
            return out
        }

        guard let codec = chooseAudioCodec(src: src, format: format, settings: s, tools: tools),
              let encoder = codec.encoder(tools) else { return nil }

        var channels = s.audioChannels > 0 ? s.audioChannels : src.channels
        channels = max(1, min(channels, codec.maxChannels))
        var sampleRate = s.audioSampleRate > 0 ? s.audioSampleRate : src.sampleRate
        var a: [String] = []

        switch codec {
        case .pcm:
            let bits = s.audioBitDepth > 0 ? s.audioBitDepth : (src.isLossless ? (src.bitDepth ?? 16) : 16)
            let enc = pcmEncoder(bits: bits, float: src.isFloat || s.audioBitDepth == 32, bigEndian: format.pcmBigEndian)
            a = ["-c:a:\(i)", enc.name]
            out.bytesPerSecond = Double(sampleRate * channels * enc.bits) / 8
            out.summary = "PCM \(enc.bits) bit"
        case .flac, .alac:
            let bits = s.audioBitDepth > 0 ? min(s.audioBitDepth, 24) : (src.isLossless ? min(src.bitDepth ?? 16, 24) : 16)
            let deep = bits > 16
            a = ["-c:a:\(i)", encoder, "-sample_fmt:a:\(i)", codec == .flac ? (deep ? "s32" : "s16") : (deep ? "s32p" : "s16p")]
            if codec == .flac { a += ["-compression_level:a:\(i)", "8"] }
            if deep { a += ["-bits_per_raw_sample:a:\(i)", "24"] }
            let pcm = Double(sampleRate * channels * (deep ? 24 : 16)) / 8
            let sameShape = channels == src.channels && sampleRate == src.sampleRate
            if src.isLossless, !src.codec.hasPrefix("pcm_"), sameShape, let b = src.bitrate, b > 0 {
                out.bytesPerSecond = min(b / 8 * (codec == .alac ? 1.1 : 1.0), pcm)
                out.rough = true
            } else {
                out.bytesPerSecond = pcm * (deep ? 0.68 : 0.6)
                out.rough = true
            }
            out.summary = L("{1} {2} bit (veszteségmentes)", codec.shortTitle, deep ? 24 : 16)
        default:
            let kbps = s.audioBitrateKbps > 0
                ? Int(min(Double(s.audioBitrateKbps) * (channels > 2 && s.audioBitrateKbps < 384 ? 2 : 1), maxBitrate(codec, channels: channels)))
                : autoAudioBitrate(codec: codec, src: src, channels: channels)
            a = ["-c:a:\(i)", encoder, "-b:a:\(i)", "\(kbps)k"]
            if encoder == "vorbis" { a += ["-strict", "-2"] }
            if codec == .opus {
                sampleRate = 48000
                // A libopus nem fogad el minden csatornakiosztást (pl. 5.1(side)).
                if channels > 2 { a += ["-filter:a:\(i)", "aformat=channel_layouts=7.1|5.1|quad|stereo"] }
            }
            if sampleRate > 48000 { sampleRate = 48000 }
            if format.muxer == "flv", codec == .mp3 { sampleRate = sampleRate >= 44100 ? 44100 : sampleRate >= 22050 ? 22050 : 11025 }
            out.bytesPerSecond = Double(kbps) * 1000 / 8
            out.rough = [.opus, .vorbis, .wma].contains(codec)
            out.summary = "\(codec.shortTitle) \(kbps) kb/s"
        }
        if channels != src.channels { a += ["-ac:a:\(i)", "\(channels)"] }
        if sampleRate != src.sampleRate { a += ["-ar:a:\(i)", "\(sampleRate)"] }
        if channels != src.channels { out.summary += ", " + Fmt.channels(channels) }
        if sampleRate != src.sampleRate { out.summary += ", " + Fmt.sampleRate(sampleRate) }
        out.args = a
        return out
    }

    // MARK: - Konténer-többlet

    static func overhead(format: OutputFormat, payload: Double, duration: Double, fps: Double, audioStreams: Int) -> Double {
        let frames = max(fps, 0) * duration + Double(audioStreams) * 45 * duration
        switch format.muxer {
        case "mp4", "mov", "ipod", "3gp":
            return payload * 0.0015 + frames * 14 + 4096
        case "matroska", "webm":
            return payload * 0.002 + frames * 9 + 2048
        case "mpegts":
            return payload * 0.022 + frames * 90 + duration * 3800 + 2048
        case "avi":
            return payload * 0.004 + frames * 26 + 8192
        case "flv":
            return payload * 0.003 + frames * 18 + 1024
        case "asf":
            return payload * 0.03 + 8192
        case "vob", "mpeg":
            return payload * 0.02 + 4096
        case "adts":
            return duration * 47 * 7
        case "wav", "aiff":
            return 256
        case "ogg", "opus":
            return payload * 0.012 + 4096
        case "mp3":
            // Xing/LAME fejléc-keret, kódolási késleltetés kitöltése, ID3-címke.
            return payload * 0.002 + 2560
        case "flac":
            return payload * 0.002 + 8192
        default:
            return payload * 0.01 + 1024
        }
    }

    // MARK: - Fő belépési pont

    static func plan(info: MediaInfo, settings s: ConversionSettings, output: URL, tools: FFTools = .shared,
                     workDir: URL, safeMode: Bool = false) -> ConversionPlan {
        let format = s.format
        switch format.kind {
        case .image:
            return imagePlan(info: info, settings: s, format: format)
        case .audio:
            return audioPlan(info: info, settings: s, format: format, output: output, tools: tools, safeMode: safeMode)
        case .video:
            if format.isGIF { return gifPlan(info: info, settings: s, format: format, output: output, workDir: workDir, safeMode: safeMode) }
            return videoPlan(info: info, settings: s, format: format, output: output, tools: tools, workDir: workDir, safeMode: safeMode)
        }
    }

    private struct Clip {
        var start: Double
        var duration: Double
        var trimmed: Bool
        var inputArgs: [String]
    }

    private static func clip(info: MediaInfo, s: ConversionSettings) -> Clip {
        let total = info.duration
        var start = 0.0, end = total
        if s.trimEnabled, total > 0 {
            start = clamp(s.trimStart, 0, total)
            end = s.trimEnd > start ? min(s.trimEnd, total) : total
        }
        let trimmed = s.trimEnabled && total > 0 && (start > 0.001 || end < total - 0.001)
        var args: [String] = []
        if trimmed {
            if start > 0.001 { args += ["-ss", secs(start)] }
            if end < total - 0.001 { args += ["-to", secs(end)] }
        }
        args += ["-i", info.url.path]
        return Clip(start: start, duration: max(end - start, 0), trimmed: trimmed, inputArgs: args)
    }

    static let globalArgs = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-progress", "pipe:1", "-nostats"]

    /// A VideoToolbox dekóder a gyakori kodekeknél; ha a folyam nem támogatott, az ffmpeg magától szoftveresre vált.
    static func hardwareDecodeArgs(src: VideoStream, copied: Bool, safeMode: Bool) -> [String] {
        // A ProRes szoftveres dekódolása is gyors, az átlátszó (alfa) folyamoknál pedig a szoftveres út a biztos.
        guard !copied, !safeMode, !src.hasAlpha, ["h264", "hevc"].contains(src.codec) else { return [] }
        return ["-hwaccel", "videotoolbox"]
    }

    private static func metadataArgs(_ s: ConversionSettings) -> [String] {
        s.keepMetadata ? ["-map_metadata", "0"] : ["-map_metadata", "-1", "-map_chapters", "-1"]
    }

    // MARK: Videó

    private static func videoPlan(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat, output: URL,
                                  tools: FFTools, workDir: URL, safeMode: Bool) -> ConversionPlan {
        var plan = ConversionPlan()
        guard let src = info.video.first else {
            plan.notes.append(L("A fájl nem tartalmaz videósávot."))
            plan.blocked = true
            return plan
        }
        let c = clip(info: info, s: s)
        plan.outputDuration = c.duration

        // --- Képkockasebesség
        var outFps = s.fps > 0 ? s.fps : src.fps
        var fpsChanged = s.fps > 0 && src.fps > 0 && abs(s.fps - src.fps) > 0.01

        // --- Kodek és másolhatóság
        let chosen = chooseVideoCodec(src: src, format: format, settings: s, tools: tools)
        let preGeo = geometry(src: src, settings: s, codec: nil, isGIF: false)
        let explicitMatches = s.videoCodec.map { $0.probeNames.contains(src.codec) } ?? true
        let copyVideo = format.copyVideo.contains(src.codec) && explicitMatches && !preGeo.userScaled && !fpsChanged
            && s.qualityMode == .source && !(c.trimmed && s.trimExact)

        // --- Hang
        var audioSources: [AudioStream] = []
        if !s.removeAudio, !Formats.availableAudioCodecs(format, tools: tools).isEmpty {
            if s.audioTrack >= 0, let t = info.audio.first(where: { $0.index == s.audioTrack }) {
                audioSources = [t]
            } else {
                audioSources = format.multiAudio ? info.audio : Array(info.audio.prefix(1))
            }
        }
        var audioArgs: [String] = []
        var audioMaps: [String] = []
        var audioBytesPerSecond = 0.0
        var audioSummaries: [String] = []
        var allAudioCopied = true
        var mapped = 0
        var audioSettings = s
        let targetBytes = clamp(s.targetSizeMB, 0.01, 10_000_000) * 1_000_000
        if s.qualityMode == .targetSize, s.audioBitrateKbps == 0, c.duration > 0, !audioSources.isEmpty {
            // Célméretnél a hang ne vigye el a helyet a kép elől: ha a keret negyedénél többet foglalna, kisebb bitrátát kap.
            let full = audioSources.compactMap { planAudio(src: $0, outIndex: 0, format: format, s: s, tools: tools)?.bytesPerSecond }.reduce(0, +)
            if full * c.duration > targetBytes * 0.25,
               let codec = chooseAudioCodec(src: audioSources[0], format: format, settings: s, tools: tools), !codec.bitrates.isEmpty {
                let share = targetBytes * 0.25 * 8 / c.duration / 1000 / Double(audioSources.count)
                let steps = codec.bitrates.sorted()
                audioSettings.audioBitrateKbps = steps.last { Double($0) <= share } ?? steps[0]
            }
        }
        for a in audioSources {
            guard let p = planAudio(src: a, outIndex: mapped, format: format, s: audioSettings, tools: tools) else { continue }
            audioMaps += ["-map", "0:\(a.index)"]
            audioArgs += p.args
            audioBytesPerSecond += p.bytesPerSecond
            if !audioSummaries.contains(p.summary) { audioSummaries.append(p.summary) }
            allAudioCopied = allAudioCopied && p.copied
            mapped += 1
        }
        if mapped > 0 {
            plan.audioSummary = audioSummaries.joined(separator: "; ") + (mapped > 1 ? " · " + L("{1} sáv", mapped) : "")
            plan.audioCopied = allAudioCopied
        } else if !info.audio.isEmpty {
            plan.audioSummary = L("eltávolítva")
        }
        let audioBytes = audioBytesPerSecond * c.duration

        // --- Videó
        var videoArgs: [String] = []
        var filters: [String] = []
        var rate = VideoRate()
        var encoderName = ""
        var videoBytes = 0.0
        var videoRough = false
        var codecForSample: VCodec?

        if copyVideo {
            videoArgs = ["-c:v", "copy"]
            if src.codec == "hevc", format.usesHvc1Tag { videoArgs += ["-tag:v", "hvc1"] }
            plan.videoCopied = true
            plan.outputWidth = src.width
            plan.outputHeight = src.height
            videoBytes = (src.bitrate ?? 0) / 8 * c.duration
            videoRough = src.bitrate == nil
            plan.videoSummary = L("{1} – másolás újrakódolás nélkül (veszteségmentes)", CodecNames.video(src.codec))
            if c.trimmed, c.start > 0.001 {
                plan.notes.append(L("Másoláskor a vágás eleje a megelőző kulcsképkockához igazodik. Képkockapontos vágáshoz kapcsold be a „Pontos vágás” opciót."))
            }
        } else {
            guard let codec = chosen else {
                plan.notes.append(L("Ehhez a formátumhoz nincs elérhető videokódoló."))
            plan.blocked = true
                return plan
            }
            codecForSample = codec
            let geo = geometry(src: src, settings: s, codec: codec, isGIF: false)
            if let n = geo.note { plan.notes.append(n) }
            plan.outputWidth = geo.width
            plan.outputHeight = geo.height
            // Célméretnél a kétmenetes szoftveres kódolás tartja pontosan a méretet.
            let softwareForSize = s.qualityMode == .targetSize && codec.supportsBitrate
                && codec.softwareEncoders.contains { tools.encoders.contains($0) }
            if softwareForSize, s.hardware, codec.hasHardware(tools) {
                plan.notes.append(L("Célméretnél kétmenetes szoftveres kódolás fut, mert az tartja pontosan a méretet."))
            }
            guard let encoder = codec.encoder(hardware: s.hardware && !softwareForSize, tools: tools,
                                              width: geo.width, height: geo.height) else {
                plan.notes.append(L("A(z) {1} kódoló nem érhető el.", codec.title))
            plan.blocked = true
                return plan
            }
            encoderName = encoder

            if codec == .mpeg2 || codec == .mpeg1, outFps > 0,
               !standardRates.contains(where: { abs($0 - outFps) < 0.01 }) {
                outFps = standardRates.min { abs($0 - outFps) < abs($1 - outFps) } ?? 25
                fpsChanged = true
            }

            if src.isInterlaced { filters.append("bwdif=mode=send_frame:deint=interlaced") }
            // A képkockák ritkítása az átméretezés elé kerül, hogy az eldobott kockákkal ne legyen munka.
            if fpsChanged, outFps > 0 { filters.append("fps=\(String(format: "%.5g", outFps))") }
            if geo.width != src.width || geo.height != src.height || src.nonSquarePixels {
                filters.append("scale=\(geo.width):\(geo.height):flags=lanczos")
                filters.append("setsar=1")
            }

            rate = videoRate(codec: codec, encoder: encoder, src: src, s: s, width: geo.width, height: geo.height,
                             fps: outFps, duration: c.duration, audioBytes: audioBytes, format: format)
            videoArgs = encoderBaseArgs(codec: codec, encoder: encoder, src: src, s: s, format: format) + rate.args
            if fpsChanged, outFps > 0 { videoArgs += ["-r", String(format: "%.5g", outFps)] }

            let isHW = encoder.hasSuffix("_videotoolbox")
            var summary = codec.shortTitle + (isHW ? " " + L("(hardveres)") : "") + " – " + rate.label
            var detail: [String] = []
            if geo.width != src.width || geo.height != src.height { detail.append("\(geo.width)×\(geo.height)") }
            if fpsChanged { detail.append(Fmt.fps(outFps) + " fps") }
            if !detail.isEmpty { summary += " · " + detail.joined(separator: ", ") }
            plan.videoSummary = summary

            if !rate.applicable { plan.notes.append(L("Ennél a kodeknél a bitráta nem állítható; a minőségi profil érvényes.")) }
            if src.isHDR, !codec.supports10Bit {
                plan.notes.append(L("A forrás HDR, de a(z) {1} csak 8 bites: a színek fakóbbak lehetnek. H.265-tel a HDR megmarad.", codec.shortTitle))
            }
            if src.isInterlaced { plan.notes.append(L("A váltottsoros forrás kódolás közben progresszívvá alakul.")) }

            // Becslés
            let pixels = Double(geo.width * geo.height)
            let fpsEst = outFps > 0 ? outFps : 30
            if let b = rate.expectedBitrate {
                videoBytes = b / 8 * c.duration
                videoRough = rate.upperBound
            } else if let q = rate.qualityPercent {
                var model = x264Model(crf: crf264(q), pixels: pixels, fps: fpsEst) * encoderFactor(encoder)
                if codec == .mjpeg { model = pixels * fpsEst * (0.4 + 2.2 * pow(q / 100, 3)) }
                if codec.control == .legacy, codec != .mjpeg { model *= 1.0 }
                if let cap = rate.cap { model = min(model, cap * 0.9) }
                // A forrásnál lényegesen több információt az újrakódolás sem tartalmazhat.
                if let b = src.bitrate, let sf = sourceFactor(src.codec), rate.cap == nil {
                    let ceiling = b / sf * encoderFactor(encoder) * 1.6
                        * pow(pixels / Double(max(src.width * src.height, 1)), 0.75)
                    model = min(model, ceiling)
                }
                videoBytes = model / 8 * c.duration
                videoRough = true
            } else {
                // Veszteségmentes (FFV1): a nyers adat nagyjából 45%-a.
                let bitsPerPixel = Double(src.bitDepth) * 1.5
                videoBytes = pixels * fpsEst * bitsPerPixel * 0.45 / 8 * c.duration
                videoRough = true
            }
        }

        // --- Feliratok
        var subMaps: [String] = []
        var subArgs: [String] = []
        if s.keepSubtitles, !safeMode, format.subtitles != .none {
            var n = 0
            for sub in info.subtitles {
                var codecArg: String?
                switch format.subtitles {
                case .movText: codecArg = sub.isText ? "mov_text" : nil
                case .webvtt: codecArg = sub.isText ? "webvtt" : nil
                case .matroska:
                    if sub.codec == "mov_text" { codecArg = "srt" }
                    else if ["subrip", "ass", "ssa", "webvtt", "hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle"].contains(sub.codec) { codecArg = "copy" }
                    else if sub.isText { codecArg = "srt" }
                case .none: break
                }
                guard let codecArg else { continue }
                subMaps += ["-map", "0:\(sub.index)"]
                subArgs += ["-c:s:\(n)", codecArg]
                n += 1
            }
            if n > 0 { plan.hasExtras = true }
        }

        // --- Összeállítás
        var pre = globalArgs
        if plan.videoCopied, ["avi", "mpegts", "mpeg", "vob", "flv"].contains(where: { info.formatName.contains($0) }) {
            pre += ["-fflags", "+genpts"]
        }
        // Hardveres dekódolás (bitre azonos eredmény, nagy felbontásnál sokszoros sebesség).
        let decodeArgs = hardwareDecodeArgs(src: src, copied: plan.videoCopied, safeMode: safeMode)
        if !decodeArgs.isEmpty {
            pre += decodeArgs
            plan.hasExtras = true
        }
        let filterArgs = filters.isEmpty ? [] : ["-vf", filters.joined(separator: ",")]
        let head = pre + c.inputArgs + ["-map", "0:\(src.index)"]
        var tail = ["-max_muxing_queue_size", "4096"] + metadataArgs(s) + format.extraArgs
        if c.trimmed, !plan.videoCopied { tail += ["-copypriorss", "0"] }
        tail += ["-f", format.muxer, output.path]

        if rate.twoPass {
            let log = workDir.appendingPathComponent("pass").path
            var p1 = videoArgs, p2 = videoArgs
            if encoderName == "libx265" {
                p1 += ["-x265-params", "pass=1:stats=\(log).x265:log-level=error"]
                p2 += ["-x265-params", "pass=2:stats=\(log).x265:log-level=error"]
            } else {
                p1 += ["-pass", "1", "-passlogfile", log]
                p2 += ["-pass", "2", "-passlogfile", log]
            }
            plan.passes = [
                head + filterArgs + p1 + ["-an", "-sn", "-f", "null", "/dev/null"],
                head + audioMaps + subMaps + filterArgs + p2 + audioArgs + subArgs + tail,
            ]
        } else {
            var v = videoArgs
            if encoderName == "libx265" { v += ["-x265-params", "log-level=error"] }
            plan.passes = [head + audioMaps + subMaps + filterArgs + v + audioArgs + subArgs + tail]
        }

        // --- Méretbecslés
        let fpsForOverhead = outFps > 0 ? outFps : 30
        let payload = videoBytes + audioBytes
        let over = overhead(format: format, payload: payload, duration: c.duration, fps: fpsForOverhead, audioStreams: mapped)
        plan.estimate.bytes = Int64(payload + over)
        if s.qualityMode == .targetSize, rate.applicable, !plan.videoCopied, Double(plan.estimate.bytes) > targetBytes * 1.05 {
            plan.notes.append(L("Ekkora hosszhoz a célméret túl kicsi: a fájl ennél nagyobb lesz."))
        }
        if plan.videoCopied, plan.audioCopied || mapped == 0, !c.trimmed, info.fileSize > 0,
           mapped == info.audio.count || info.audio.isEmpty {
            // Tiszta átcsomagolás: a kimenet gyakorlatilag a forrás mérete.
            let srcPayload = Double(info.fileSize) * 0.997
            plan.estimate.bytes = Int64(srcPayload + overhead(format: format, payload: srcPayload, duration: c.duration,
                                                             fps: fpsForOverhead, audioStreams: mapped))
            plan.estimate.precision = .exact
        } else {
            plan.estimate.precision = videoRough ? .rough : .exact
        }

        if plan.videoCopied, c.trimmed, c.start > 0.001, c.duration > 0 {
            let perSecond = payload / c.duration
            let assumed = min(c.start, 1.0)
            plan.estimate.bytes += Int64(perSecond * assumed)
            plan.estimate.precision = .rough
            plan.copyTrim = CopyTrimSpec(url: info.url, streamIndex: src.index, start: c.start, bytesPerSecond: perSecond,
                                         assumedExtra: assumed)
        }

        if videoRough, !plan.videoCopied, let codec = codecForSample, !encoderName.isEmpty {
            var sampleVideo = videoArgs
            if encoderName == "libx265" { sampleVideo += ["-x265-params", "log-level=error"] }
            let sampleFilters = filterArgs
            let url = info.url
            let index = src.index
            let pixels = Double(plan.outputWidth * plan.outputHeight)
            let decodeCost = Double(src.width * src.height) * (src.fps > 0 ? src.fps : 30) / (2_073_600 * 30)
                * (decodeArgs.isEmpty ? 0.25 : 0.06)
            let cost = pixels * (outFps > 0 ? outFps : 30) / (2_073_600 * 30) * encoderCost(encoderName, speed: s.speed) + decodeCost
            let intra = codec.control == .profile || codec.control == .lossless || codec == .mjpeg
            plan.sample = SampleSpec(
                makeArgs: { start, length, out in
                    ["-hide_banner", "-nostdin", "-y", "-loglevel", "error"] + decodeArgs
                        + ["-ss", secs(start), "-t", secs(length), "-i", url.path, "-map", "0:\(index)"]
                        + sampleFilters + sampleVideo + ["-an", "-sn", "-f", "matroska", out.path]
                },
                fileExtension: "mkv",
                fixedBytes: audioBytes,
                keyframeWeight: (intra || rate.expectedBitrate != nil) ? 0 : 5,
                fps: outFps > 0 ? outFps : 30,
                costPerSecond: max(cost, 0.05),
                overheadFactor: payload > 0 ? 1 + over / payload : 1.005,
                clipStart: c.start,
                clipDuration: c.duration
            )
        }
        return plan
    }

    // MARK: GIF

    private static func gifPlan(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat, output: URL,
                                workDir: URL, safeMode: Bool = false) -> ConversionPlan {
        var plan = ConversionPlan()
        guard let src = info.video.first else { return plan }
        let c = clip(info: info, s: s)
        let decodeArgs = hardwareDecodeArgs(src: src, copied: false, safeMode: safeMode)
        if !decodeArgs.isEmpty { plan.hasExtras = true }
        plan.outputDuration = c.duration
        let geo = geometry(src: src, settings: s, codec: nil, isGIF: true)
        plan.outputWidth = geo.width
        plan.outputHeight = geo.height
        var fps = s.fps > 0 ? s.fps : (src.fps > 0 ? src.fps : 15)
        fps = min(fps, 50)
        let q = s.qualityMode == .constant ? s.qualityPercent : 90
        let colors = q >= 70 ? 256 : q >= 45 ? 128 : q >= 25 ? 64 : 32
        let dither = q >= 80 ? "sierra2_4a" : q >= 45 ? "bayer:bayer_scale=3" : "none"
        let pre = "fps=\(String(format: "%.5g", fps)),scale=\(geo.width):\(geo.height):flags=lanczos,setsar=1"
        let palette = workDir.appendingPathComponent("palette.png").path
        let use = "paletteuse=dither=\(dither):diff_mode=rectangle"

        plan.passes = [
            globalArgs + decodeArgs + c.inputArgs + ["-map", "0:\(src.index)", "-vf", "\(pre),palettegen=max_colors=\(colors):stats_mode=diff",
                                        "-update", "1", "-frames:v", "1", palette],
            globalArgs + decodeArgs + c.inputArgs + ["-i", palette, "-lavfi", "[0:\(src.index)]\(pre)[x];[x][1:v]\(use)",
                                        "-loop", "0", "-f", "gif", output.path],
        ]
        plan.videoSummary = L("GIF – {1}×{2}, {3} fps, {4} szín", geo.width, geo.height, Fmt.fps(fps), colors)
        if !info.audio.isEmpty { plan.audioSummary = L("eltávolítva (a GIF nem tárol hangot)") }

        let frames = fps * c.duration
        let bytesPerPixel = q >= 80 ? 0.55 : q >= 45 ? 0.4 : 0.28
        plan.estimate = SizeEstimate(bytes: Int64(Double(geo.width * geo.height) * frames * bytesPerPixel + 1024), precision: .rough)

        let url = info.url, index = src.index
        plan.sample = SampleSpec(
            makeArgs: { start, length, out in
                ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-ss", secs(start), "-t", secs(length), "-i", url.path,
                 "-lavfi", "[0:\(index)]\(pre),split[a][b];[a]palettegen=max_colors=\(colors):stats_mode=diff[p];[b][p]\(use)",
                 "-f", "gif", out.path]
            },
            fileExtension: "gif",
            fixedBytes: 0,
            keyframeWeight: 0,
            fps: fps,
            costPerSecond: max(Double(geo.width * geo.height) * fps / (2_073_600 * 30) * 2, 0.05),
            overheadFactor: 1,
            clipStart: c.start,
            clipDuration: c.duration
        )
        return plan
    }

    // MARK: Hang

    private static func audioPlan(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat, output: URL,
                                  tools: FFTools, safeMode: Bool) -> ConversionPlan {
        var plan = ConversionPlan()
        let c = clip(info: info, s: s)
        plan.outputDuration = c.duration
        let source = (s.audioTrack >= 0 ? info.audio.first { $0.index == s.audioTrack } : nil) ?? info.audio.first
        guard let src = source, let planned = planAudio(src: src, outIndex: 0, format: format, s: s, tools: tools) else {
            plan.notes.append(L("A fájl nem tartalmaz hangsávot."))
            plan.blocked = true
            return plan
        }
        plan.audioSummary = planned.summary
        plan.audioCopied = planned.copied
        plan.videoCopied = true   // nincs videó: az átcsomagolás megítélésében semleges

        var args = globalArgs + c.inputArgs + ["-map", "0:\(src.index)"]
        var coverBytes = 0.0
        if format.supportsCover, s.keepMetadata, !safeMode, let idx = info.coverIndex,
           ["mjpeg", "png"].contains(info.coverCodec ?? "") {
            args += ["-map", "0:\(idx)", "-c:v", "copy", "-disposition:v", "attached_pic"]
            plan.hasExtras = true
            if info.audio.count == 1, let b = src.bitrate, info.duration > 0 {
                let rest = Double(info.fileSize) * 0.99 - b / 8 * info.duration
                coverBytes = clamp(rest, 0, 30_000_000)
            }
        } else {
            args += ["-vn"]
        }
        args += planned.args + metadataArgs(s)
        if c.trimmed { args += ["-copypriorss", "0"] }
        args += ["-f", format.muxer, output.path]
        plan.passes = [args]

        let payload = planned.bytesPerSecond * c.duration
        let over = overhead(format: format, payload: payload, duration: c.duration, fps: 0, audioStreams: 1)
        plan.estimate = SizeEstimate(bytes: Int64(payload + over + coverBytes), precision: planned.rough ? .rough : .exact)

        if planned.rough, !planned.copied {
            let url = info.url, index = src.index, encodeArgs = planned.args, muxer = format.muxer
            plan.sample = SampleSpec(
                makeArgs: { start, length, out in
                    ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-ss", secs(start), "-t", secs(length), "-i", url.path,
                     "-map", "0:\(index)", "-vn"] + encodeArgs + ["-map_metadata", "-1", "-f", muxer, out.path]
                },
                fileExtension: format.ext,
                fixedBytes: coverBytes,
                keyframeWeight: 0,
                fps: 0,
                costPerSecond: 0.01,
                overheadFactor: 1,
                clipStart: c.start,
                clipDuration: c.duration
            )
        }
        return plan
    }

    // MARK: Kép (az átalakítást az ImageEngine végzi; itt csak leírás és durva becslés készül)

    private static func imagePlan(info: MediaInfo, settings s: ConversionSettings, format: OutputFormat) -> ConversionPlan {
        var plan = ConversionPlan()
        let size = ImageEngine.outputSize(info: info, settings: s, format: format)
        plan.outputWidth = size.width
        plan.outputHeight = size.height
        var parts = ["\(format.name) – \(size.width)×\(size.height)"]
        if ImageEngine.usesLossless(info: info, settings: s, format: format) {
            parts.append(L("veszteségmentes"))
        } else if format.imageLossy {
            parts.append(L("minőség {1}%", Int(ImageEngine.quality(settings: s, format: format))))
        } else {
            parts.append(L("veszteségmentes"))
        }
        plan.videoSummary = parts.joined(separator: ", ")
        if info.kind == .video { plan.notes.append(L("Állókép a videó {1} időpontjából.", Fmt.timecode(s.frameTime))) }
        if let d = info.image, d.hasAlpha, !format.imageAlpha { plan.notes.append(L("Az átlátszó részek fehér hátteret kapnak.")) }
        if let d = info.image, d.frameCount > 1 { plan.notes.append(L("Többképes fájl: az első kép kerül átalakításra.")) }
        if format.squareSizes != nil { plan.notes.append(L("Az ikon négyzetes, szabványos méretre igazodik.")) }
        plan.estimate = SizeEstimate(bytes: ImageEngine.roughBytes(info: info, settings: s, format: format), precision: .rough)
        return plan
    }
}
