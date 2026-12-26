import Foundation

/// Megjelenítési segédfüggvények (a felület nyelvéhez igazodó számformátummal).
enum Fmt {
    static var locale: Locale { Localizer.current.locale }

    static func num(_ v: Double, _ digits: Int) -> String {
        String(format: "%.\(digits)f", locale: locale, v)
    }

    static func bytes(_ b: Int64) -> String {
        let v = Double(b)
        if v < 1000 { return L("{1} bájt", b) }
        if v < 1e6 { return num(v / 1e3, v < 1e4 ? 1 : 0) + " kB" }
        if v < 1e9 { return num(v / 1e6, v < 1e8 ? 1 : 0) + " MB" }
        return num(v / 1e9, 2) + " GB"
    }

    static func duration(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "–" }
        if s < 10 { return L("{1} mp", num(s, 1)) }
        let t = Int(s.rounded())
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Szerkeszthető időkód: "1:02:03.5" vagy "2:03.5".
    static func timecode(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let whole = Int(s)
        let frac = s - Double(whole)
        let h = whole / 3600, m = (whole % 3600) / 60, sec = whole % 60
        var str = h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
        let tenths = Int((frac * 10).rounded(.down))
        if tenths > 0 { str += ".\(tenths)" }
        return str
    }

    /// "1:02:03.5", "2:03", "75.2" → másodperc.
    static func parseTime(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !cleaned.isEmpty else { return nil }
        let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var total = 0.0
        for part in parts {
            guard let v = Double(part), v >= 0 else { return nil }
            total = total * 60 + v
        }
        return total
    }

    static func bitrate(_ bps: Double) -> String {
        if bps >= 1e6 { return num(bps / 1e6, bps >= 1e7 ? 0 : 1) + " Mb/s" }
        return num(bps / 1e3, 0) + " kb/s"
    }

    static func fps(_ f: Double) -> String {
        guard f > 0 else { return "–" }
        if abs(f - f.rounded()) < 0.005 { return "\(Int(f.rounded()))" }
        return num(f, 2)
    }

    static func sampleRate(_ sr: Int) -> String {
        let k = Double(sr) / 1000
        return (abs(k - k.rounded()) < 0.001 ? "\(Int(k.rounded()))" : num(k, k * 10 == (k * 10).rounded() ? 1 : 2)) + " kHz"
    }

    static func channels(_ n: Int) -> String {
        switch n {
        case 1: return L("monó")
        case 2: return L("sztereó")
        case 6: return "5.1"
        case 8: return "7.1"
        default: return L("{1} csatorna", n)
        }
    }

    static func percentChange(from old: Int64, to new: Int64) -> String {
        guard old > 0 else { return "" }
        let p = (Double(new) / Double(old) - 1) * 100
        if abs(p) < 0.5 { return "±0%" }
        return (p > 0 ? "+" : "−") + num(abs(p), abs(p) < 10 ? 1 : 0) + "%"
    }
}

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }
