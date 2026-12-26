import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in AppModel.shared.add(urls: urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard AppModel.shared.isConverting else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = L("Folyamatban van egy átalakítás")
            alert.informativeText = L("Ha most kilépsz, a félkész fájl törlődik.")
            alert.addButton(withTitle: L("Kilépés"))
            alert.addButton(withTitle: L("Mégse"))
            return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppModel.shared.shutdown() }
    }
}

struct ConverterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared
    @StateObject private var language = LanguageManager.shared

    var body: some Scene {
        Window("Converter", id: "main") {
            ContentView()
                // Nyelvváltáskor a teljes nézetfa újraépül az új szövegekkel (az állapot a modellben él).
                .id(language.current)
                .environment(\.locale, language.current.locale)
                .environmentObject(model)
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(L("Fájlok hozzáadása…")) { model.openPanel() }
                    .keyboardShortcut("o")
            }
            CommandGroup(after: .newItem) {
                Divider()
                Button(L("Konvertálás")) { model.start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.isConverting || model.pendingCount == 0)
                Button(L("Megszakítás")) { model.cancel() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!model.isConverting)
                Divider()
                Button(L("Kész elemek eltávolítása")) { model.clearFinished() }
                Button(L("Lista ürítése")) { model.clear() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
            }
        }

        Settings { SettingsView() }
    }
}

/// Diagnosztika: a felület képernyőn kívüli kirajzolása PNG-be (képernyőfelvétel nélkül).
///   --render-preview <kimeneti mappa> [fájlok…] [--select N] [--dark] [--set kulcs=érték …] [--to formátum]
@MainActor
enum PreviewRenderer {
    static func run(_ args: [String]) {
        guard let outPath = args.first else {
            print("használat: --render-preview <mappa> [fájlok…] [--select N] [--dark] [--to formátum] [--set k=v …] [--name név]")
            return
        }
        var files: [URL] = [], select = 0, dark = false, sets: [String] = [], to: String?, name = "preview"
        var runConversion = false, outFolder: String?, midShot = false, settingsShot = false, switchTo: AppLanguage?
        var width = 1120.0, height = 740.0
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--select": i += 1; select = Int(args[i]) ?? 0
            case "--dark": dark = true
            case "--settings": settingsShot = true
            case "--switch-to": i += 1; switchTo = AppLanguage(rawValue: args[i])
            case "--set": i += 1; sets.append(args[i])
            case "--to": i += 1; to = args[i]
            case "--name": i += 1; name = args[i]
            case "--run": runConversion = true
            case "--mid": midShot = true
            case "--out": i += 1; outFolder = args[i]
            case "--size":
                i += 1
                let p = args[i].split(separator: "x").compactMap { Double($0) }
                if p.count == 2 { width = p[0]; height = p[1] }
            default: files.append(URL(fileURLWithPath: args[i]))
            }
            i += 1
        }
        let outDir = URL(fileURLWithPath: outPath)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)

        let model = AppModel.shared
        model.persistsPreferences = false
        model.outputMode = .source
        if let outFolder {
            try? FileManager.default.createDirectory(atPath: outFolder, withIntermediateDirectories: true)
            model.customFolder = URL(fileURLWithPath: outFolder)
            model.outputMode = .custom
        }
        model.add(urls: files)
        // Megvárjuk az elemzést és a bélyegképeket.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, model.scanning > 0 || model.items.contains(where: { $0.status == .probing }) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if model.items.indices.contains(select) {
            let item = model.items[select]
            model.selection = item.id
            if let to { item.setFormat(to) }
            if !sets.isEmpty {
                var s = item.settings
                CLI.apply(sets, to: &s)
                if let info = item.info { s.normalize(for: info) }
                item.settings = s
            }
        }
        // A becslés pontosítása is fusson le.
        let settle = Date().addingTimeInterval(90)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        while Date() < settle, model.items.contains(where: { $0.refining }) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        if let switchTo { LanguageManager.shared.preview(switchTo) }   // élő nyelvváltás a már betöltött listával
        let locale = Localizer.current.locale
        let host = settingsShot
            ? NSHostingView(rootView: AnyView(SettingsView()))
            : NSHostingView(rootView: AnyView(ContentView().environment(\.locale, locale).environmentObject(model)))
        if settingsShot { width = host.fittingSize.width; height = host.fittingSize.height }
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = app.appearance
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        host.layoutSubtreeIfNeeded()

        func shoot(_ shotName: String) {
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("nem sikerült a kirajzolás"); return }
            host.cacheDisplay(in: host.bounds, to: rep)
            let url = outDir.appendingPathComponent("\(shotName).png")
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: url)
                print("mentve: \(url.path)")
            }
        }

        if runConversion {
            // A teljes felületi folyamat: indítás, állapotkövetés, eredmény.
            model.start()
            var shotTaken = !midShot
            let limit = Date().addingTimeInterval(600)
            while Date() < limit, model.isConverting {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                if !shotTaken, model.overallProgress > 0.25 {
                    shotTaken = true
                    shoot(name + "-mid")
                }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            for item in model.items {
                let est = item.estimateAtStart.bytes
                switch item.status {
                case .done:
                    let dev = est > 0 ? (Double(item.resultSize) / Double(est) - 1) * 100 : 0
                    print("KÉSZ  \(item.url.lastPathComponent) → \(item.resultURL?.lastPathComponent ?? "?")  \(Fmt.bytes(item.resultSize)) (becslés: \(Fmt.bytes(est)), eltérés \(String(format: "%+.1f", dev))%)  \(String(format: "%.1f", item.elapsed)) mp")
                case .failed(let m): print("HIBA  \(item.url.lastPathComponent): \(m)")
                default: print("\(item.status)  \(item.url.lastPathComponent)")
                }
            }
        }
        shoot(name)
        model.shutdown()
    }
}
