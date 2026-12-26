import Foundation
import AppKit

/// A teljes sor-kezelés önellenőrzése (szünet, megszakítás, névütközés, hibás bemenetek) a valódi AppModel-lel.
@MainActor
enum FlowTest {
    static func run(src: URL, out: URL) -> (total: Int, failures: Int) {
        var total = 0, failures = 0
        let fm = FileManager.default
        NSApplication.shared.setActivationPolicy(.accessory)
        let model = AppModel.shared
        model.persistsPreferences = false

        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            total += 1
            if !ok { failures += 1 }
            print("\(ok ? "OK  " : "HIBA") \(name)\(detail.isEmpty ? "" : "  (\(detail))")")
        }
        @discardableResult
        func spin(_ limit: Double, until condition: () -> Bool = { false }) -> Bool {
            let end = Date().addingTimeInterval(limit)
            while Date() < end {
                if condition() { return true }
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            return condition()
        }
        /// Tiszta lap: új kimeneti mappa és a megadott fájlok betöltve.
        func load(_ folder: String, _ files: [URL], format: String? = nil, set: [String] = []) -> URL {
            model.clear()
            let dir = out.appendingPathComponent(folder)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            model.customFolder = dir
            model.outputMode = .custom
            model.add(urls: files)
            spin(30) { model.scanning == 0 && !model.items.contains { $0.status == .probing } }
            for item in model.items {
                if let format { item.setFormat(format) }
                if !set.isEmpty { var s = item.settings; CLI.apply(set, to: &s); item.settings = s }
            }
            return dir
        }
        func finish(_ limit: Double = 60) -> Bool { spin(limit) { !model.isConverting } }
        func outputs(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
        func s(_ name: String) -> URL { src.appendingPathComponent(name) }
        func isDone(_ i: QueueItem) -> Bool { i.status == .done }

        // Mappa hozzáadása, ismétlődés kiszűrése
        let folder = out.appendingPathComponent("bemenet")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...12 { try? fm.copyItem(at: s("i_photo.jpg"), to: folder.appendingPathComponent("k\(i).jpg")) }
        try? "nem média".write(to: folder.appendingPathComponent("jegyzet.txt"), atomically: true, encoding: .utf8)
        var dir = load("mappa", [folder, folder.appendingPathComponent("k1.jpg")], format: "png", set: ["resize=longEdge:900"])
        check("mappa bejárása, ismétlődés nélkül", model.items.count == 12, "\(model.items.count) fájl")
        check("természetes sorrend", model.items.first?.url.lastPathComponent == "k1.jpg" && model.items.last?.url.lastPathComponent == "k12.jpg")

        // Szünet képeknél: a futók befejeződnek, új nem indul
        model.start()
        spin(20) { model.batchDone >= 1 }
        model.togglePause()
        spin(2.5)
        let atPause = model.batchDone
        spin(1)
        check("szünetnél nem indul új kép", model.isConverting && model.batchDone == atPause && atPause < 12, "\(atPause) kész a szünet alatt")
        model.togglePause()
        check("folytatás után mind elkészül", finish() && model.items.allSatisfy(isDone) && outputs(dir).count == 12)
        check("haladás a végén 100%", model.overallProgress == 1 && model.batchDone == model.batchTotal)

        // Megszakítás szünet közben
        dir = load("megszakitas", (1...12).map { folder.appendingPathComponent("k\($0).jpg") }, format: "heic")
        model.start()
        model.togglePause()
        model.cancel()
        check("szünet közben megszakítható", finish(20))
        check("megszakítás után nincs várakozó", !model.items.contains { $0.isBusy })
        check("nem marad félkész fájl", outputs(dir).count == model.items.filter(isDone).count)
        model.start()
        check("megszakítás után újraindítható", finish() && model.items.allSatisfy(isDone))

        // Azonos nevű források (kis- és nagybetű, eltérő kiterjesztés) egyszerre
        let twins = out.appendingPathComponent("ikrek")
        for sub in ["a", "b", "c"] { try? fm.createDirectory(at: twins.appendingPathComponent(sub), withIntermediateDirectories: true) }
        try? fm.copyItem(at: s("a_mp3.mp3"), to: twins.appendingPathComponent("a/Zene.mp3"))
        try? fm.copyItem(at: s("a_flac24.flac"), to: twins.appendingPathComponent("b/zene.flac"))
        try? fm.copyItem(at: s("a_mp3.mp3"), to: twins.appendingPathComponent("c/ZENE.mp3"))
        dir = load("ikrek-ki", [twins], format: "m4a")
        model.start()
        check("azonos nevek nem írják felül egymást", finish() && outputs(dir).count == 3 && Set(model.items.compactMap { $0.resultURL?.path.lowercased() }).count == 3,
              outputs(dir).joined(separator: ", "))

        // Futás közben eltávolított elem
        dir = load("eltavolitas", (1...12).map { folder.appendingPathComponent("k\($0).jpg") }, format: "png")
        model.start()
        if let last = model.items.last { model.remove(last) }
        check("várakozó elem eltávolítható", finish() && model.items.count == 11 && outputs(dir).count == 11 && model.overallProgress == 1)

        // Kétmenetes kódolás szüneteltetése és a hátralévő idő
        dir = load("szunet-video", [s("v_h264.mp4")], format: "mp4", set: ["size=2"])
        model.start()
        spin(20) { (model.items.first?.progress ?? 0) > 0.1 }
        model.togglePause()
        spin(0.5)
        let frozen = model.items.first?.progress ?? 0
        spin(2)
        check("videó szüneteltethető", model.isConverting && abs((model.items.first?.progress ?? 1) - frozen) < 0.02)
        model.togglePause()
        check("videó a szünet után elkészül", finish(90) && model.items.allSatisfy(isDone))
        let size = model.items.first?.resultSize ?? 0
        check("célméret tartása", size > 1_500_000 && size < 2_100_000, "\(size) bájt")

        // Szünet a két menet határán: akármikor nyomják meg, nem haladhat tovább
        dir = load("szunet-hatar", [s("v_h264.mp4")], format: "mp4", set: ["size=2", "speed=fast"])
        model.start()
        spin(20) { (model.items.first?.progress ?? 0) > 0.42 }
        model.togglePause()
        spin(0.4)
        let edge = model.items.first?.progress ?? 0
        spin(1.5)
        check("szünet a menetek határán is tart", !model.isConverting || abs((model.items.first?.progress ?? 1) - edge) < 0.02)
        model.cancel()
        check("szünetelő videó megszakítható", finish(15) && outputs(dir).isEmpty)

        // Túl kicsi célméret: figyelmeztetés, és a hang sem viszi el a teljes keretet
        _ = load("apro", [s("v_h264.mp4")], format: "mp4", set: ["size=0.3"])
        let tiny = model.items.first
        check("kis célméretnél kisebb hangbitráta", (tiny?.plan.audioSummary ?? "").contains("AAC"), tiny?.plan.audioSummary ?? "–")
        _ = load("lehetetlen", [s("v_h264.mp4")], format: "mp4", set: ["size=0.02"])
        check("teljesíthetetlen célméret jelzése", model.items.first?.plan.notes.contains(L("Ekkora hosszhoz a célméret túl kicsi: a fájl ennél nagyobb lesz.")) ?? false)

        // Extrém számok a beviteli mezőkben: nem omolhat össze
        if let item = model.items.first {
            for v in [Int.max, Int.min, 0, 99_999_999_999] {
                var x = item.settings
                x.resolution = -1; x.customWidth = v; x.customHeight = v
                for m in QualityMode.allCases {
                    x.qualityMode = m
                    x.targetSizeMB = Double(v); x.videoBitrateKbps = Double(v)
                    item.settings = x
                }
                x.formatID = "jpg"; x.resizeWidth = v; x.resizeHeight = v
                for m in ImageResizeMode.allCases { x.resizeMode = m; item.settings = x }
            }
        }
        check("extrém értékek kezelése", true)

        // Írásvédett célmappa: érthető hiba
        dir = load("vedett", [s("i_gray.png"), s("a_mp3.mp3")])
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        model.start()
        _ = finish()
        let message = L("Ebbe a mappába nem lehet menteni: {1}", dir.path)
        check("írásvédett mappa jelzése", model.items.allSatisfy { $0.status == .failed(message) }, model.items.map { "\($0.status)" }.joined(separator: "; "))
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        model.start()
        check("javítás után újrapróbálható", finish() && model.items.allSatisfy(isDone))

        // Sérült és különleges nevű fájlok
        let odd = out.appendingPathComponent("furcsa")
        try? fm.createDirectory(at: odd, withIntermediateDirectories: true)
        try? Data(repeating: 7, count: 50_000).write(to: odd.appendingPathComponent("hibas.mp4"))
        fm.createFile(atPath: odd.appendingPathComponent("ures.jpg").path, contents: Data())
        if let part = try? Data(contentsOf: s("v_h264.mp4")).prefix(400_000) { try? part.write(to: odd.appendingPathComponent("csonka.mp4")) }
        try? fm.copyItem(at: s("a_mp3.mp3"), to: odd.appendingPathComponent("50% 'idéző\" %03d [x]; $HOME.mp3"))
        try? fm.copyItem(at: s("i_gray.png"), to: odd.appendingPathComponent("árvíztűrő 🎬 kép.png"))
        dir = load("furcsa-ki", [odd])
        for item in model.items where item.info?.kind == .audio { item.setFormat("wav") }
        let unsupported = model.items.filter { if case .unsupported = $0.status { return true }; return false }.count
        check("sérült fájlok felismerése", unsupported == 3, "\(unsupported) elutasítva")
        model.start()
        check("különleges fájlnevek", finish() && model.items.filter(isDone).count == 2, outputs(dir).joined(separator: ", "))

        // Félbeszakadt pontosítás nem ragad be
        _ = load("becsles", (1...6).map { folder.appendingPathComponent("k\($0).jpg") }, format: "heic")
        for item in model.items { model.selection = item.id; spin(0.03) }
        check("minden becslés pontos lesz", spin(40) { model.items.allSatisfy { $0.estimate.precision == .exact && !$0.refining } },
              "\(model.items.filter { $0.estimate.precision == .exact }.count) / 6")

        // Takarítás
        model.clear()
        spin(0.5)
        let leftovers = ((try? fm.contentsOfDirectory(atPath: TempStore.root.path)) ?? []).filter { !$0.hasPrefix("thumb-") }
        check("nem marad ideiglenes fájl", leftovers.isEmpty, leftovers.joined(separator: ", "))
        return (total, failures)
    }
}
