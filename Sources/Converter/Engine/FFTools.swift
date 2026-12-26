import Foundation

/// Megkeresi az ffmpeg / ffprobe / cwebp programokat (először az appba csomagoltat),
/// és lekérdezi, mely kódolók és konténerek érhetők el.
final class FFTools: @unchecked Sendable {
    static let shared = FFTools()

    let ffmpeg: URL?
    let ffprobe: URL?
    let cwebp: URL?
    let encoders: Set<String>
    let muxers: Set<String>
    let version: String
    let isBundled: Bool

    var isUsable: Bool { ffmpeg != nil && ffprobe != nil }

    private init() {
        let fm = FileManager.default
        var dirs: [URL] = []
        if let env = ProcessInfo.processInfo.environment["CONVERTER_FFMPEG_DIR"], !env.isEmpty {
            dirs.append(URL(fileURLWithPath: env))
        }
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        dirs.append(helpers)
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"].map { URL(fileURLWithPath: $0) }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs += path.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        }

        func find(_ name: String, verify: [String]) -> (url: URL, output: String)? {
            var seen = Set<String>()
            for dir in dirs {
                let url = dir.appendingPathComponent(name)
                guard seen.insert(url.path).inserted, fm.isExecutableFile(atPath: url.path) else { continue }
                let res = Shell.run(url, verify, timeout: 15)
                if res.ok { return (url, res.out) }
            }
            return nil
        }

        // A lekérdezések külön folyamatok: egyszerre futtatva az indulás töredék idő.
        final class Found: @unchecked Sendable { var probe: URL?; var cwebp: URL?; var encoders = ""; var muxers = "" }
        let found = Found()
        let group = DispatchGroup()
        func background(_ work: @escaping () -> Void) { DispatchQueue.global(qos: .userInitiated).async(group: group, execute: work) }

        background { found.cwebp = find("cwebp", verify: ["-version"])?.url }
        let ff = find("ffmpeg", verify: ["-hide_banner", "-version"])
        background {
            // Az ffprobe-ot lehetőleg az ffmpeg mellől vesszük, hogy a verziók egyezzenek.
            if let sibling = ff?.url.deletingLastPathComponent().appendingPathComponent("ffprobe"),
               fm.isExecutableFile(atPath: sibling.path), Shell.run(sibling, ["-hide_banner", "-version"], timeout: 15).ok {
                found.probe = sibling
            } else {
                found.probe = find("ffprobe", verify: ["-hide_banner", "-version"])?.url
            }
        }
        if let ff {
            background { found.encoders = Shell.run(ff.url, ["-hide_banner", "-encoders"], timeout: 20).out }
            background { found.muxers = Shell.run(ff.url, ["-hide_banner", "-muxers"], timeout: 20).out }
        }
        group.wait()

        ffmpeg = ff?.url
        ffprobe = found.probe
        cwebp = found.cwebp
        isBundled = ff?.url.path.hasPrefix(helpers.path) ?? false

        var enc = Set<String>(), mux = Set<String>()
        var ver = ""
        if let first = ff?.output.split(separator: "\n").first {
            let words = first.split(separator: " ")
            if words.count >= 3 { ver = String(words[2]) }
        }
        for line in found.encoders.split(separator: "\n") {
            let t = line.split(separator: " ", omittingEmptySubsequences: true)
            guard t.count >= 2, t[0].count == 6, let k = t[0].first, "VAS".contains(k) else { continue }
            enc.insert(String(t[1]))
        }
        for line in found.muxers.split(separator: "\n") {
            let t = line.split(separator: " ", omittingEmptySubsequences: true)
            guard t.count >= 2, t[0] == "E" || t[0] == "DE" else { continue }
            for name in t[1].split(separator: ",") { mux.insert(String(name)) }
        }
        encoders = enc
        muxers = mux
        version = ver
    }
}
