import Foundation
import ImageIO
import CoreGraphics

/// Parancssori diagnosztika és önteszt (felület nélkül):
///   --probe <fájl>
///   --formats
///   --convert <fájl> --to <formátum> [--out <mappa>] [--set kulcs=érték …] [--no-sample]
///   --selftest <munkamappa> [--only video|audio|image|params]
enum CLI {
    static func handle(_ args: [String]) -> Bool {
        guard args.count > 1 else { return false }
        switch args[1] {
        case "--probe":
            for path in args.dropFirst(2) { probe(path) }
        case "--check-l10n":
            var problems = Localizer.validate()
            // A választás mentése: csak a csomag nélküli programból, hogy a telepített app beállítását ne érintse.
            if Bundle.main.bundleIdentifier == nil {
                MainActor.assumeIsolated {
                    let system = LanguageManager.systemLanguage()
                    for lang in AppLanguage.allCases {
                        LanguageManager.shared.select(lang)
                        if LanguageManager.storedLanguage() != lang || Localizer.current != lang { problems.append("a választás nem marad meg: \(lang)") }
                    }
                    LanguageManager.shared.select(nil)
                    if LanguageManager.storedLanguage() != system || Localizer.current != system { problems.append("nem áll vissza a rendszer nyelvére") }
                    if AppLanguage.best(for: ["ja-JP", "sv"]) != .en || AppLanguage.best(for: ["ja-JP", "de-AT"]) != .de { problems.append("rendszernyelv-választás") }
                    print("nyelvválasztás ellenőrizve, a rendszer nyelve: \(system.nativeName)")
                }
            }
            problems.forEach { print($0) }
            print("\(Translations.rows.count) szöveg, \(AppLanguage.allCases.count) nyelv, \(problems.count) hiba")
            exit(problems.isEmpty ? 0 : 1)
        case "--formats":
            formats()
        case "--convert":
            exit(convert(Array(args.dropFirst(2))) ? 0 : 1)
        case "--selftest":
            exit(SelfTest.run(Array(args.dropFirst(2))) ? 0 : 1)
        case "--render-preview":
            let rest = Array(args.dropFirst(2))
            MainActor.assumeIsolated { PreviewRenderer.run(rest) }
        case "--bench":
            let rest = Array(args.dropFirst(2))
            MainActor.assumeIsolated { Bench.run(rest) }
        default:
            return false
        }
        return true
    }

    static func probe(_ path: String) {
        do {
            let info = try MediaProbe.probe(URL(fileURLWithPath: path))
            print("\(info.url.lastPathComponent): \(info.kind.title) · \(info.formatLong) · \(Fmt.bytes(info.fileSize))")
            print("  \(info.summary)")
            for v in info.video {
                print("  videó #\(v.index): \(v.codec) \(v.width)×\(v.height) \(v.pixFmt) \(Fmt.fps(v.fps)) fps " +
                      "bitráta=\(v.bitrate.map { Fmt.bitrate($0) } ?? "?")\(v.bitrateIsEstimated ? " (becsült)" : "") " +
                      "forgatás=\(v.rotation) hdr=\(v.isHDR) váltottsoros=\(v.isInterlaced)")
            }
            for a in info.audio {
                print("  hang #\(a.index): \(a.codec) \(a.channels) cs \(a.sampleRate) Hz \(a.sampleFmt) bit=\(a.bitDepth ?? 0) " +
                      "bitráta=\(a.bitrate.map { Fmt.bitrate($0) } ?? "?") nyelv=\(a.language ?? "-")")
            }
            for s in info.subtitles { print("  felirat #\(s.index): \(s.codec) \(s.language ?? "-")") }
            if let c = info.coverCodec { print("  borító: \(c)") }
            if let i = info.image {
                print("  kép: \(i.width)×\(i.height) \(i.bitDepth) bit alfa=\(i.hasAlpha) tájolás=\(i.orientation) " +
                      "típus=\(i.typeID ?? "-") képek=\(i.frameCount) ffmpeg=\(i.viaFFmpeg)")
            }
        } catch {
            print("\(path): HIBA – \(error.localizedDescription)")
        }
    }

    static func formats() {
        let t = FFTools.shared
        print("ffmpeg: \(t.ffmpeg?.path ?? "nincs") (\(t.version))\(t.isBundled ? " [beágyazott]" : "")")
        print("ffprobe: \(t.ffprobe?.path ?? "nincs")")
        print("cwebp: \(t.cwebp?.path ?? "nincs")")
        for kind in MediaKind.allCases {
            print("\(kind.title):")
            for f in Formats.available(kind) {
                let v = Formats.availableVideoCodecs(f).map { $0.shortTitle }.joined(separator: ", ")
                let a = Formats.availableAudioCodecs(f).map { $0.shortTitle }.joined(separator: ", ")
                print("  \(f.id.padding(toLength: 7, withPad: " ", startingAt: 0)) \(f.name.padding(toLength: 12, withPad: " ", startingAt: 0))" +
                      (v.isEmpty ? "" : " videó: \(v)") + (a.isEmpty ? "" : " hang: \(a)"))
            }
        }
    }

    /// "kulcs=érték" párok alkalmazása a beállításokra.
    static func apply(_ pairs: [String], to s: inout ConversionSettings) {
        for pair in pairs {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let v = kv[1]
            switch kv[0] {
            case "vcodec": s.videoCodec = VCodec(rawValue: v)
            case "quality": s.qualityMode = QualityMode(rawValue: v) ?? .source
            case "q": s.qualityPercent = Double(v) ?? 70; s.qualityMode = .constant
            case "vb": s.videoBitrateKbps = Double(v) ?? 5000; s.qualityMode = .bitrate
            case "size": s.targetSizeMB = Double(v) ?? 25; s.qualityMode = .targetSize
            case "res": s.resolution = Int(v) ?? 0
            case "custom":
                let p = v.split(separator: "x").compactMap { Int($0) }
                if p.count == 2 { s.resolution = -1; s.customWidth = p[0]; s.customHeight = p[1] }
            case "fps": s.fps = Double(v) ?? 0
            case "speed": s.speed = SpeedPreset(rawValue: v) ?? .balanced
            case "hw": s.hardware = v == "1"
            case "acodec": s.audioCodec = ACodec(rawValue: v)
            case "ab": s.audioBitrateKbps = Int(v) ?? 0
            case "ac": s.audioChannels = Int(v) ?? 0
            case "ar": s.audioSampleRate = Int(v) ?? 0
            case "bits": s.audioBitDepth = Int(v) ?? 0
            case "track": s.audioTrack = Int(v) ?? -1
            case "noaudio": s.removeAudio = v == "1"
            case "trim":
                let p = v.split(separator: "-").compactMap { Double($0) }
                if p.count == 2 { s.trimEnabled = true; s.trimStart = p[0]; s.trimEnd = p[1] }
            case "exact": s.trimExact = v == "1"
            case "iq": s.imageQuality = Double(v) ?? 0
            case "lossless": s.imageLossless = Int(v) ?? -1
            case "resize":
                let p = v.split(separator: ":").map(String.init)
                if p.count >= 2 {
                    s.resizeMode = ImageResizeMode(rawValue: p[0]) ?? .none
                    if s.resizeMode == .percent { s.resizePercent = Double(p[1]) ?? 50 }
                    let d = p[1].split(separator: "x").compactMap { Int($0) }
                    if let w = d.first { s.resizeWidth = w }
                    if d.count > 1 { s.resizeHeight = d[1] }
                }
            case "frame": s.frameTime = Double(v) ?? 0
            case "meta": s.keepMetadata = v == "1"
            case "subs": s.keepSubtitles = v == "1"
            default: print("ismeretlen beállítás: \(kv[0])")
            }
        }
    }

    struct Outcome {
        var ok = false
        var message = ""
        var estimate: Int64 = 0
        var roughEstimate: Int64 = 0
        var precision: Precision = .rough
        var actual: Int64 = 0
        var seconds = 0.0
        var plan = ConversionPlan()
        var output: URL?
    }

    /// Egy átalakítás lefuttatása becsléssel és ellenőrzéssel.
    static func runCase(info: MediaInfo, settings input: ConversionSettings, outDir: URL, sample: Bool = true,
                        verbose: Bool = false) -> Outcome {
        var o = Outcome()
        var s = input
        s.normalize(for: info)
        let format = s.format
        let fm = FileManager.default
        let output = OutputNaming.uniqueURL(source: info.url, ext: format.ext, directory: outDir)
        let work = fm.temporaryDirectory.appendingPathComponent("converter-cli-\(UUID().uuidString)")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let plan = Planner.plan(info: info, settings: s, output: output, workDir: work)
        o.plan = plan
        o.roughEstimate = plan.estimate.bytes
        o.estimate = plan.estimate.bytes
        o.precision = plan.estimate.precision
        if verbose {
            for (i, pass) in plan.passes.enumerated() { print("  [\(i + 1). menet] ffmpeg " + pass.joined(separator: " ")) }
        }
        let estimator = SampleEstimator()
        if format.kind == .image {
            if let exact = try? ImageEngine.measure(info: info, settings: s, workDir: work) {
                o.estimate = exact
                o.precision = .exact
            }
        } else if sample, let spec = plan.sample, let refined = estimator.measure(spec: spec) {
            o.estimate = refined
            o.precision = .sampled
        } else if sample, let spec = plan.copyTrim, let delta = estimator.measureCopyTrim(spec: spec) {
            o.estimate = plan.estimate.bytes + delta
            o.precision = .sampled
        }

        let started = Date()
        do {
            o.actual = try ConversionRunner().run(info: info, settings: s, output: output) { _ in }
        } catch {
            o.message = error.localizedDescription
            return o
        }
        o.seconds = Date().timeIntervalSince(started)
        o.output = output

        // Ellenőrzés: a kimenet olvasható-e, és megfelel-e a tervnek.
        if format.id == "pdf" {
            let pages = CGPDFDocument(output as CFURL)?.numberOfPages ?? 0
            o.ok = pages == 1
            o.message = o.ok ? "" : "a PDF nem olvasható vissza"
            return o
        }
        guard let result = try? MediaProbe.probe(output) else {
            o.message = "a kimenet nem olvasható vissza"
            return o
        }
        var problems: [String] = []
        if result.kind != format.kind, !(format.isGIF && result.kind == .image) {
            problems.append("típus: \(result.kind.rawValue)")
        }
        if format.kind != .image, !(format.isGIF && result.kind == .image) {
            let expected = plan.outputDuration
            // Másolásos vágásnál a kimenet a megelőző kulcsképkockától indul, ezért hosszabb lehet.
            let slack = plan.copyTrim != nil ? plan.copyTrim!.start + 0.6 : 0
            if result.duration < expected - max(0.6, expected * 0.04) || result.duration > expected + max(0.6, expected * 0.04) + slack {
                problems.append("hossz \(Fmt.num(result.duration, 2)) ≠ \(Fmt.num(expected, 2))")
            }
        }
        if format.kind == .video, let v = result.video.first, plan.outputWidth > 0,
           v.width != plan.outputWidth || v.height != plan.outputHeight {
            problems.append("méret \(v.width)×\(v.height) ≠ \(plan.outputWidth)×\(plan.outputHeight)")
        }
        if format.kind == .image, let i = result.image, i.width != plan.outputWidth || i.height != plan.outputHeight {
            problems.append("méret \(i.width)×\(i.height) ≠ \(plan.outputWidth)×\(plan.outputHeight)")
        }
        if format.kind == .video, !format.isGIF, plan.audioSummary != nil, plan.audioSummary?.hasPrefix("eltávolítva") == false,
           result.audio.isEmpty {
            problems.append("hiányzik a hang")
        }
        o.ok = problems.isEmpty
        o.message = problems.joined(separator: "; ")
        return o
    }

    static func convert(_ args: [String]) -> Bool {
        guard let path = args.first else { print("használat: --convert <fájl> --to <formátum> [--out <mappa>] [--set k=v …]"); return false }
        var to = "mp4", outDir: URL?, sets: [String] = [], sample = true
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--to": i += 1; if i < args.count { to = args[i] }
            case "--out": i += 1; if i < args.count { outDir = URL(fileURLWithPath: args[i]) }
            case "--set": i += 1; if i < args.count { sets.append(args[i]) }
            case "--no-sample": sample = false
            default:
                // Csak kulcs=érték párokat fogadunk el; egy elgépelt kimeneti útvonal ne indítson csendben átalakítást.
                guard args[i].contains("="), !args[i].contains("/") else {
                    print("ismeretlen argumentum: \(args[i])\nhasználat: --convert <fájl> --to <formátum> [--out <mappa>] [--set k=v …]")
                    return false
                }
                sets.append(args[i])
            }
            i += 1
        }
        guard Formats.byID(to) != nil else { print("ismeretlen formátum: \(to)"); return false }
        if let outDir { try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) }
        do {
            let info = try MediaProbe.probe(URL(fileURLWithPath: path))
            var s = ConversionSettings(formatID: to)
            s.applyFormatDefaults(for: info)
            apply(sets, to: &s)
            let dir = outDir ?? info.url.deletingLastPathComponent()
            print("forrás: \(info.summary) · \(Fmt.bytes(info.fileSize))")
            let o = runCase(info: info, settings: s, outDir: dir, sample: sample, verbose: true)
            if let v = o.plan.videoSummary { print("videó: \(v)") }
            if let a = o.plan.audioSummary { print("hang: \(a)") }
            for n in o.plan.notes { print("megjegyzés: \(n)") }
            print("becslés: \(Fmt.bytes(o.estimate)) (\(o.precision)) · gyors becslés: \(Fmt.bytes(o.roughEstimate))")
            if o.actual > 0 {
                print("eredmény: \(Fmt.bytes(o.actual)) · eltérés \(Fmt.percentChange(from: o.actual, to: o.estimate)) · \(Fmt.num(o.seconds, 1)) mp")
                print("kimenet: \(o.output?.path ?? "")")
            }
            if !o.ok { print("HIBA: \(o.message)") }
            return o.ok
        } catch {
            print("HIBA: \(error.localizedDescription)")
            return false
        }
    }
}
