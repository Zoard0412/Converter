import SwiftUI
import AppKit

/// Teljesítménymérés a teljes felületi úton (lista, elemzés, átalakítás), képernyőn kívüli ablakkal.
///   --bench <kimeneti mappa> [--to formátum] [--no-run] fájlok vagy mappák…
@MainActor
enum Bench {
    static func run(_ args: [String]) {
        guard let out = args.first else { print("használat: --bench <mappa> [--to formátum] [--no-run] <fájlok…>"); return }
        var to: String?, convert = true, urls: [URL] = []
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--to": i += 1; to = i < args.count ? args[i] : nil
            case "--no-run": convert = false
            default: urls.append(URL(fileURLWithPath: args[i]))
            }
            i += 1
        }
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.accessory)

        func ms(_ since: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - since) * 1000 }
        func cpu() -> Double {
            var u = rusage()
            getrusage(RUSAGE_SELF, &u)
            return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        }
        var worst = 0.0
        /// Pörgeti a fő szálat, és méri a leghosszabb megakadást.
        func spin(_ limit: Double, while condition: () -> Bool) {
            let end = CFAbsoluteTimeGetCurrent() + limit
            while CFAbsoluteTimeGetCurrent() < end, condition() {
                let t = CFAbsoluteTimeGetCurrent()
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
                worst = max(worst, ms(t))
            }
        }
        func report(_ name: String, _ time: Double, _ cpuUsed: Double) {
            print(name.padding(toLength: 22, withPad: " ", startingAt: 0)
                  + String(format: "%8.2f mp   CPU %6.2f mp   leghosszabb megakadás %6.0f ms", time / 1000, cpuUsed, worst))
            worst = 0
        }

        var t = CFAbsoluteTimeGetCurrent()
        _ = FFTools.shared.isUsable
        print(String(format: "ffmpeg felderítése     %8.2f mp", ms(t) / 1000))

        let model = AppModel.shared
        model.persistsPreferences = false
        model.customFolder = URL(fileURLWithPath: out)
        model.outputMode = .custom
        let host = NSHostingView(rootView: ContentView().environmentObject(model))
        host.frame = NSRect(x: 0, y: 0, width: 1120, height: 740)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        spin(1) { true }
        worst = 0

        t = CFAbsoluteTimeGetCurrent()
        var c = cpu()
        model.add(urls: urls)
        worst = ms(t)
        spin(60) { model.scanning > 0 }
        spin(300) { model.items.contains { $0.status == .probing } }
        report("betöltés (\(model.items.count) fájl)", ms(t), cpu() - c)

        if let to {
            t = CFAbsoluteTimeGetCurrent()
            c = cpu()
            for item in model.items { item.setFormat(to) }
            worst = ms(t)
            spin(0.2) { true }
            report("formátumváltás", ms(t), cpu() - c)
        }
        if convert {
            t = CFAbsoluteTimeGetCurrent()
            c = cpu()
            model.start()
            spin(900) { model.isConverting }
            report("átalakítás", ms(t), cpu() - c)
            var done = 0, failed = 0, bytes: Int64 = 0
            for item in model.items {
                if item.status == .done { done += 1; bytes += item.resultSize } else { failed += 1; print("  nem kész: \(item.url.lastPathComponent) \(item.status)") }
            }
            print("kész: \(done), nem kész: \(failed), összesen \(bytes) bájt")
        }
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        print(String(format: "legnagyobb memória     %8.0f MB", Double(u.ru_maxrss) / 1_048_576))
        model.shutdown()
    }
}
