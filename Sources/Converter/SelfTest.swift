import Foundation
import ImageIO

/// Önteszt: szintetikus forrásokat készít, majd minden elérhető formátumba átalakítja őket,
/// ellenőrzi a kimenetet, és összeveti a becsült méretet a ténylegessel.
enum SelfTest {
    static func run(_ args: [String]) -> Bool {
        guard let dirPath = args.first else { print("használat: --selftest <munkamappa> [--only video|audio|image|params|flow]"); return false }
        var only: String?
        if let i = args.firstIndex(of: "--only"), i + 1 < args.count { only = args[i + 1] }
        let extra = args.dropFirst().filter { !$0.hasPrefix("--") && $0 != only }

        let root = URL(fileURLWithPath: dirPath)
        let src = root.appendingPathComponent("src"), out = root.appendingPathComponent("out")
        let fm = FileManager.default
        try? fm.removeItem(at: out)
        try? fm.createDirectory(at: src, withIntermediateDirectories: true)
        try? fm.createDirectory(at: out, withIntermediateDirectories: true)

        let tools = FFTools.shared
        guard let ffmpeg = tools.ffmpeg else { print("nincs ffmpeg"); return false }
        print("ffmpeg \(tools.version) – \(ffmpeg.path)")

        func gen(_ name: String, _ args: [String]) {
            let url = src.appendingPathComponent(name)
            guard !fm.fileExists(atPath: url.path) else { return }
            let r = Shell.run(ffmpeg, ["-hide_banner", "-loglevel", "error", "-y"] + args + [url.path], timeout: 300)
            if !r.ok { print("forrás nem készült el: \(name) – \(r.err.suffix(300))") }
        }
        let video = "testsrc2=size=1280x720:rate=30,noise=alls=6:allf=t"
        let tone = "sine=frequency=330:sample_rate=48000,volume=0.5"
        let noise = "anoisesrc=color=pink:sample_rate=48000:amplitude=0.25"

        // Feliratfájl a HEVC/MKV forráshoz
        let srt = src.appendingPathComponent("sub.srt")
        try? "1\n00:00:00,500 --> 00:00:02,500\nElső felirat\n\n2\n00:00:03,000 --> 00:00:05,000\nMásodik felirat\n".write(to: srt, atomically: true, encoding: .utf8)

        gen("v_h264.mp4", ["-f", "lavfi", "-i", video, "-f", "lavfi", "-i", noise, "-t", "8", "-c:v", "libx264", "-crf", "21",
                           "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "160k", "-ac", "2"])
        gen("v_hevc10.mkv", ["-f", "lavfi", "-i", "testsrc2=size=1920x1080:rate=25,noise=alls=4:allf=t", "-f", "lavfi", "-i", noise,
                             "-i", srt.path, "-t", "6", "-map", "0:v", "-map", "1:a", "-map", "2:s", "-c:v", "libx265", "-crf", "24",
                             "-preset", "fast", "-pix_fmt", "yuv420p10le", "-x265-params", "log-level=error", "-ac", "6",
                             "-c:a", "ac3", "-b:a", "448k", "-c:s", "srt"])
        gen("v_prores.mov", ["-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24", "-f", "lavfi", "-i", tone, "-t", "4",
                             "-c:v", "prores_ks", "-profile:v", "2", "-pix_fmt", "yuv422p10le", "-c:a", "pcm_s24le", "-ac", "2"])
        gen("v_vp9.webm", ["-f", "lavfi", "-i", "testsrc2=size=854x480:rate=30,noise=alls=5:allf=t", "-f", "lavfi", "-i", noise,
                           "-t", "6", "-c:v", "libvpx-vp9", "-crf", "34", "-b:v", "0", "-cpu-used", "5", "-c:a", "libopus", "-b:a", "96k", "-ac", "2"])
        gen("v_mpeg2.ts", ["-f", "lavfi", "-i", "testsrc2=size=720x576:rate=50", "-f", "lavfi", "-i", tone, "-t", "6",
                           "-vf", "interlace=scan=tff", "-c:v", "mpeg2video", "-b:v", "4M", "-flags", "+ilme+ildct", "-c:a", "mp2", "-b:a", "192k", "-ac", "2"])
        gen("v_avi.avi", ["-f", "lavfi", "-i", "testsrc2=size=640x480:rate=25", "-f", "lavfi", "-i", tone, "-t", "6",
                          "-c:v", "mpeg4", "-q:v", "4", "-vtag", "xvid", "-c:a", "libmp3lame", "-b:a", "128k", "-ac", "2"])
        gen("v_portrait60.mov", ["-f", "lavfi", "-i", "testsrc2=size=720x1280:rate=60,noise=alls=5:allf=t", "-t", "5",
                                 "-c:v", "hevc_videotoolbox", "-b:v", "6M", "-tag:v", "hvc1"])
        gen("a_flac24.flac", ["-f", "lavfi", "-i", "anoisesrc=color=pink:sample_rate=96000:amplitude=0.2", "-t", "20", "-ac", "2",
                              "-c:a", "flac", "-sample_fmt", "s32", "-bits_per_raw_sample", "24"])
        gen("a_mp3.mp3", ["-f", "lavfi", "-i", "anoisesrc=color=pink:sample_rate=44100:amplitude=0.25", "-t", "20", "-ac", "2",
                          "-c:a", "libmp3lame", "-b:a", "128k"])
        gen("a_51.wav", ["-f", "lavfi", "-i", noise, "-t", "10", "-ac", "6", "-c:a", "pcm_s16le"])
        gen("cover.jpg", ["-f", "lavfi", "-i", "testsrc2=size=600x600", "-frames:v", "1", "-update", "1"])
        gen("a_cover.m4a", ["-f", "lavfi", "-i", noise, "-i", src.appendingPathComponent("cover.jpg").path, "-t", "15",
                            "-map", "0:a", "-map", "1:v", "-c:a", "aac", "-b:a", "192k", "-ac", "2", "-c:v", "copy",
                            "-disposition:v", "attached_pic"])
        gen("i_photo.jpg", ["-f", "lavfi", "-i", "mandelbrot=size=3000x2000,noise=alls=8", "-frames:v", "1", "-update", "1", "-q:v", "3"])
        gen("i_alpha.png", ["-f", "lavfi", "-i", "testsrc2=size=800x600,format=rgba,colorchannelmixer=aa=0.6", "-frames:v", "1", "-update", "1"])
        gen("i_16.tiff", ["-f", "lavfi", "-i", "testsrc2=size=1200x800,format=rgb48le", "-frames:v", "1", "-update", "1"])
        gen("i_gray.png", ["-f", "lavfi", "-i", "testsrc2=size=640x480,format=gray", "-frames:v", "1", "-update", "1"])
        gen("i_anim.gif", ["-f", "lavfi", "-i", "testsrc2=size=320x240:rate=10", "-t", "3"])
        gen("i_pcx.pcx", ["-f", "lavfi", "-i", "testsrc2=size=400x300", "-frames:v", "1", "-update", "1"])

        // EXIF-tájolású JPEG (a képpontok fekvők, a megjelenítés álló).
        let rotated = src.appendingPathComponent("i_rot.jpg")
        if !fm.fileExists(atPath: rotated.path),
           let s = CGImageSourceCreateWithURL(src.appendingPathComponent("i_photo.jpg") as CFURL, nil),
           let img = CGImageSourceCreateImageAtIndex(s, 0, nil),
           let d = CGImageDestinationCreateWithURL(rotated as CFURL, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(d, img, [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            CGImageDestinationFinalize(d)
        }

        var failures = 0, total = 0
        var deviations: [(String, Double, Precision)] = []

        func row(_ label: String, _ target: String, _ o: CLI.Outcome) {
            total += 1
            if !o.ok { failures += 1 }
            let dev = o.actual > 0 ? (Double(o.estimate) / Double(o.actual) - 1) * 100 : 0
            if o.ok { deviations.append(("\(label)→\(target)", dev, o.precision)) }
            let status = o.ok ? "OK  " : "HIBA"
            let prec = o.precision == .exact ? "pontos" : o.precision == .sampled ? "minta " : "durva "
            let summary = [o.plan.videoSummary, o.plan.audioSummary].compactMap { $0 }.joined(separator: " | ")
            print(String(format: "%@ %@ → %@  becs. %@ (%@)  tény %@  %@%%  %.1f mp  %@%@",
                         status,
                         label.padding(toLength: 17, withPad: " ", startingAt: 0),
                         target.padding(toLength: 7, withPad: " ", startingAt: 0),
                         Fmt.bytes(o.estimate).padding(toLength: 9, withPad: " ", startingAt: 0), prec,
                         Fmt.bytes(o.actual).padding(toLength: 9, withPad: " ", startingAt: 0),
                         String(format: "%+6.1f", dev), o.seconds,
                         summary, o.ok ? "" : "  ‹\(o.message)›"))
        }

        func load(_ name: String) -> MediaInfo? {
            do { return try MediaProbe.probe(src.appendingPathComponent(name)) } catch {
                print("HIBA forrás \(name): \(error.localizedDescription)")
                failures += 1
                return nil
            }
        }

        func matrix(_ names: [String], kinds: [MediaKind]) {
            for name in names {
                guard let info = load(name) else { continue }
                print("— \(name): \(info.summary) · \(Fmt.bytes(info.fileSize))")
                for kind in kinds where Formats.targetKinds(for: info).contains(kind) {
                    for f in Formats.available(kind) {
                        var s = ConversionSettings(formatID: f.id)
                        s.applyFormatDefaults(for: info)
                        row(name, f.id, CLI.runCase(info: info, settings: s, outDir: out))
                    }
                }
            }
        }

        func params(_ name: String, _ format: String, _ sets: [String]) {
            guard let info = load(name) else { return }
            var s = ConversionSettings(formatID: format)
            s.applyFormatDefaults(for: info)
            CLI.apply(sets, to: &s)
            row(name, format + " " + sets.joined(separator: ","), CLI.runCase(info: info, settings: s, outDir: out))
        }

        if only == nil || only == "video" {
            matrix(["v_h264.mp4", "v_hevc10.mkv", "v_prores.mov", "v_vp9.webm", "v_mpeg2.ts", "v_avi.avi", "v_portrait60.mov"],
                   kinds: [.video])
            matrix(["v_hevc10.mkv"], kinds: [.audio])
            matrix(["v_h264.mp4"], kinds: [.image])
            matrix(["i_anim.gif"], kinds: [.video])
        }
        if only == nil || only == "audio" {
            matrix(["a_flac24.flac", "a_mp3.mp3", "a_51.wav", "a_cover.m4a"], kinds: [.audio])
        }
        if only == nil || only == "image" {
            matrix(["i_photo.jpg", "i_alpha.png", "i_16.tiff", "i_gray.png", "i_rot.jpg", "i_pcx.pcx"], kinds: [.image])
        }
        if only == nil || only == "params" {
            print("— paraméterezett esetek")
            for hw in ["1", "0"] {
                params("v_h264.mp4", "mp4", ["hw=\(hw)", "q=50"])
                params("v_h264.mp4", "mp4", ["hw=\(hw)", "res=480"])
                params("v_h264.mp4", "mp4", ["hw=\(hw)", "fps=15", "q=60"])
                params("v_h264.mp4", "mp4", ["hw=\(hw)", "vb=1500"])
                params("v_h264.mp4", "mp4", ["hw=\(hw)", "size=2"])
                params("v_h264.mp4", "mp4", ["hw=\(hw)", "vcodec=hevc"])
                params("v_h264.mp4", "mp4", ["hw=\(hw)", "vcodec=hevc", "q=55", "speed=fast"])
                params("v_hevc10.mkv", "mp4", ["hw=\(hw)", "res=720"])
                params("v_hevc10.mkv", "mp4", ["hw=\(hw)", "vcodec=h264"])
            }
            params("v_h264.mp4", "mp4", ["trim=2-5"])
            params("v_h264.mp4", "mkv", ["trim=2-5"])
            params("v_h264.mp4", "mkv", ["trim=2-5", "exact=1"])
            params("v_hevc10.mkv", "mp4", ["trim=1.5-4"])
            params("v_h264.mp4", "mov", ["vcodec=prores"])
            params("v_h264.mp4", "mp4", ["trim=2-5", "q=60", "hw=0"])
            params("v_h264.mp4", "mp4", ["noaudio=1"])
            params("v_h264.mp4", "mp4", ["ab=96", "ac=1"])
            params("v_h264.mp4", "mkv", ["vcodec=av1", "q=55", "speed=fast"])
            params("v_h264.mp4", "mkv", ["vcodec=av1", "size=2"])
            params("v_h264.mp4", "mkv", ["vcodec=vp9", "size=2"])
            params("v_h264.mp4", "mkv", ["vcodec=hevc", "size=2", "hw=0"])
            params("v_h264.mp4", "mkv", ["vcodec=ffv1", "res=360"])
            params("v_h264.mp4", "mkv", ["acodec=flac"])
            params("v_h264.mp4", "mkv", ["acodec=opus", "ab=64"])
            params("v_h264.mp4", "mov", ["vcodec=prores", "res=480"])
            params("v_h264.mp4", "mov", ["vcodec=prores", "q=50", "res=480"])
            params("v_h264.mp4", "mov", ["vcodec=dnxhr", "res=480"])
            params("v_h264.mp4", "mov", ["vcodec=mjpeg", "res=480"])
            params("v_h264.mp4", "avi", ["size=2"])
            params("v_h264.mp4", "avi", ["q=40"])
            params("v_h264.mp4", "webm", ["vcodec=vp8"])
            params("v_h264.mp4", "webm", ["vcodec=av1"])
            params("v_h264.mp4", "mp4", ["custom=640x640"])
            params("v_h264.mp4", "mp4", ["acodec=opus"])
            params("v_h264.mp4", "mp4", ["acodec=flac"])
            params("v_h264.mp4", "gif", ["res=240", "fps=10", "q=40"])
            params("v_h264.mp4", "jpg", ["frame=3", "iq=80"])
            params("v_h264.mp4", "webp", ["frame=3"])
            params("v_hevc10.mkv", "mp4", ["track=1", "ac=2"])
            params("v_hevc10.mkv", "mkv", ["subs=0"])
            params("v_hevc10.mkv", "mp3", ["ab=192"])
            params("v_mpeg2.ts", "mp4", ["hw=0"])
            params("a_flac24.flac", "mp3", ["ab=128"])
            params("a_flac24.flac", "wav", ["bits=16", "ar=44100"])
            params("a_flac24.flac", "flac", ["bits=16", "ar=48000"])
            params("a_flac24.flac", "m4a", ["ab=96", "ac=1"])
            params("a_51.wav", "ogg", ["acodec=opus"])
            params("a_51.wav", "ogg", ["acodec=flac"])
            params("a_mp3.mp3", "mp3", ["trim=5-12"])
            params("a_mp3.mp3", "wav", ["trim=5-12"])
            params("i_photo.jpg", "jpg", ["iq=60", "resize=percent:50"])
            params("i_photo.jpg", "heic", ["resize=longEdge:1600"])
            params("i_photo.jpg", "webp", ["iq=70", "resize=box:1000x1000"])
            params("i_photo.jpg", "webp", ["lossless=1", "resize=percent:25"])
            params("i_photo.jpg", "png", ["resize=percent:25", "meta=0"])
            params("i_alpha.png", "webp", ["lossless=0", "iq=80"])
        }
        if only == nil || only == "flow" {
            print("— sorkezelés")
            let r = MainActor.assumeIsolated { FlowTest.run(src: src, out: out) }
            total += r.total
            failures += r.failures
        }
        for path in extra {
            guard let info = try? MediaProbe.probe(URL(fileURLWithPath: path)) else { print("nem olvasható: \(path)"); continue }
            print("— \(info.url.lastPathComponent): \(info.summary) · \(Fmt.bytes(info.fileSize))")
            for kind in Formats.targetKinds(for: info) {
                for f in Formats.available(kind) {
                    var s = ConversionSettings(formatID: f.id)
                    s.applyFormatDefaults(for: info)
                    row(info.url.lastPathComponent, f.id, CLI.runCase(info: info, settings: s, outDir: out))
                }
            }
        }

        print("\n\(total) eset, \(failures) hiba")
        for p in [Precision.exact, .sampled, .rough] {
            let d = deviations.filter { $0.2 == p }.map { abs($0.1) }.sorted()
            guard !d.isEmpty else { continue }
            let name = p == .exact ? "pontos" : p == .sampled ? "mintavételes" : "durva"
            print(String(format: "becslési eltérés (%@, %d eset): medián %.1f%%, 90%% alatt %.1f%%, legnagyobb %.1f%%",
                         name, d.count, d[d.count / 2], d[min(d.count - 1, Int(Double(d.count) * 0.9))], d.last ?? 0))
        }
        let worst = deviations.sorted { abs($0.1) > abs($1.1) }.prefix(12)
        print("legnagyobb eltérések:")
        for w in worst { print(String(format: "  %+7.1f%%  %@", w.1, w.0)) }
        return failures == 0
    }
}
