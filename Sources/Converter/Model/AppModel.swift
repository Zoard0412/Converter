import SwiftUI
import AppKit
import Combine
import QuickLookThumbnailing
import UniformTypeIdentifiers

enum ItemStatus: Equatable {
    case probing
    case ready
    case waiting
    case converting
    case done
    case failed(String)
    case cancelled
    case unsupported(String)
}

/// A sor egy eleme: forrásfájl, annak adatai, a beállítások és az átalakítás állapota.
@MainActor
final class QueueItem: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    weak var model: AppModel?

    @Published var info: MediaInfo?
    @Published var settings: ConversionSettings {
        didSet { if settings != oldValue { settingsChanged() } }
    }
    @Published var status: ItemStatus = .probing
    @Published var progress: Double = 0
    @Published var speed: Double?
    /// Becsült hátralévő idő másodpercben (átalakítás közben).
    @Published var remaining: Double?
    @Published var thumbnail: NSImage?
    @Published var plan = ConversionPlan()
    @Published var estimate = SizeEstimate()
    /// Az átalakítás indításakor érvényes becslés (utólagos összevetéshez).
    @Published var estimateAtStart = SizeEstimate()
    /// Igaz, ha a becslés már a folyamatban lévő átalakítás kiírt adataiból származik.
    @Published var estimateIsLive = false
    @Published var refining = false
    @Published var resultSize: Int64 = 0
    @Published var resultURL: URL?
    @Published var elapsed: Double = 0

    /// A beállítások minden változásakor nő; az elavult háttérbecslések kiszűrésére szolgál.
    private(set) var generation = 0
    var refineAttempted = -1

    init(url: URL) {
        self.url = url
        self.settings = ConversionSettings(formatID: "mp4")
    }

    var format: OutputFormat { settings.format }

    var canConvert: Bool {
        guard info != nil, !plan.blocked else { return false }
        switch status {
        case .ready, .failed, .cancelled: return true
        default: return false
        }
    }

    var isBusy: Bool { status == .converting || status == .waiting }

    private func settingsChanged() {
        generation += 1
        refreshPlan()
        switch status {
        case .done, .failed, .cancelled: status = .ready
        default: break
        }
        model?.itemSettingsChanged(self)
    }

    func refreshPlan() {
        guard let info else { return }
        let dummy = URL(fileURLWithPath: "/tmp/converter-preview.\(settings.format.ext)")
        plan = Planner.plan(info: info, settings: settings, output: dummy, workDir: URL(fileURLWithPath: "/tmp"))
        estimate = plan.estimate
    }

    /// Formátumváltás: a formátumfüggő alapértékek beállításával.
    func setFormat(_ id: String) {
        guard let info, id != settings.formatID else { return }
        var s = settings
        let wasGIF = s.format.isGIF
        s.formatID = id
        if wasGIF, !s.format.isGIF {
            // A GIF-hez szabott felbontás és képkockasebesség ne öröklődjön más formátumra.
            s.resolution = 0
            s.fps = 0
        }
        s.applyFormatDefaults(for: info)
        s.normalize(for: info)
        settings = s
        model?.rememberFormat(id, for: info.kind)
    }

    func setKind(_ kind: MediaKind) {
        guard let info, kind != settings.format.kind else { return }
        let id = model?.preferredFormat(for: kind, source: info) ?? Formats.available(kind).first?.id
        if let id { setFormat(id) }
    }

    /// Rövid leírás a listához: mi lesz a kimenet.
    var targetSummary: String {
        var parts = [format.name]
        if let v = plan.videoSummary, format.kind != .audio {
            // A formátum neve már szerepel elöl ("GIF – 480×853…" → "480×853…").
            let stripName = format.kind == .image || v.hasPrefix(format.name + " – ")
            parts.append(stripName ? String(v.split(separator: "–", maxSplits: 1).last ?? "").trimmingCharacters(in: .whitespaces) : v)
        } else if let a = plan.audioSummary {
            parts.append(a)
        }
        return parts.joined(separator: " · ")
    }
}

enum OutputMode: String {
    case source, custom
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var items: [QueueItem] = []
    @Published var selection: QueueItem.ID? {
        didSet { if selection != oldValue, let item = selectedItem { scheduleRefine(item, delay: 0.15) } }
    }
    /// Diagnosztikai futásnál (--render-preview) semmit nem mentünk a felhasználói beállításokba.
    var persistsPreferences = true
    @Published var outputMode: OutputMode {
        didSet { if persistsPreferences { UserDefaults.standard.set(outputMode.rawValue, forKey: "outputMode") } }
    }
    @Published var customFolder: URL? {
        didSet { if persistsPreferences { UserDefaults.standard.set(customFolder?.path, forKey: "customFolder") } }
    }
    @Published var isConverting = false
    @Published var isPaused = false
    @Published var toolsMissing = false
    @Published var batchTotal = 0
    @Published var batchDone = 0
    @Published private(set) var overallProgress: Double = 0

    private let probeQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()
    private let workQueue = DispatchQueue(label: "converter.work", qos: .userInitiated, attributes: .concurrent)
    private let refineQueue = DispatchQueue(label: "converter.refine", qos: .utility)
    /// Az éppen futó átalakítások.
    private struct Running {
        let item: QueueItem
        let runner: ConversionRunner
        let output: URL
    }
    private var running: [UUID: Running] = [:]
    private var cancelRequested = false
    /// A szünetelés idejét a hátralévő idő számításából kihagyjuk.
    private var pausedAt: Double?
    private var pausedTotal = 0.0
    private var resumeWaiters: [CheckedContinuation<Void, Never>] = []
    private var estimator: SampleEstimator?
    private var refineWork: DispatchWorkItem?
    /// Amelyik fájl pontosítása már be van ütemezve, de még nem indult el.
    private weak var refinePending: QueueItem?
    private var refineRunning = 0
    /// Mappák bejárása folyik a háttérben.
    private(set) var scanning = 0
    private let cacheDir: URL
    /// Átalakítás közben a gép ne aludjon el.
    private var activity: NSObjectProtocol?
    private var itemObservers: [UUID: AnyCancellable] = [:]

    private init() {
        let d = UserDefaults.standard
        var folder: URL?
        if let path = d.string(forKey: "customFolder"), FileManager.default.fileExists(atPath: path) {
            folder = URL(fileURLWithPath: path)
        }
        let mode = OutputMode(rawValue: d.string(forKey: "outputMode") ?? "") ?? .source
        outputMode = folder == nil ? .source : mode
        customFolder = folder
        cacheDir = TempStore.root
        // Az ffmpeg felderítése a háttérben, hogy az indulás ne akadjon meg.
        DispatchQueue.global(qos: .userInitiated).async {
            let usable = FFTools.shared.isUsable
            DispatchQueue.main.async { self.toolsMissing = !usable }
        }
        DispatchQueue.global(qos: .utility).async { TempStore.removeStale() }
    }

    var selectedItem: QueueItem? { items.first { $0.id == selection } }

    /// Nyelvváltáskor az elemekben eltárolt szövegek (összegzés, megjegyzések, hibák) újraírása; a becslés megmarad.
    func languageChanged(from old: AppLanguage, to new: AppLanguage) {
        for item in items {
            let estimate = item.estimate
            item.refreshPlan()
            item.estimate = estimate
            switch item.status {
            case .failed(let m): item.status = .failed(Localizer.retranslate(m, from: old, to: new))
            case .unsupported(let m): item.status = .unsupported(Localizer.retranslate(m, from: old, to: new))
            default: break
            }
        }
        objectWillChange.send()
    }

    // MARK: Kimenet helye

    var outputDirectory: URL? { outputMode == .custom ? customFolder : nil }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Kiválasztás")
        panel.message = L("Válaszd ki, hová kerüljenek az átalakított fájlok")
        if let current = customFolder { panel.directoryURL = current }
        if panel.runModal() == .OK, let url = panel.url {
            customFolder = url
            outputMode = .custom
        } else if customFolder == nil {
            outputMode = .source
        }
    }

    func outputURL(for item: QueueItem, reserved: Set<String> = []) -> URL {
        OutputNaming.uniqueURL(source: item.url, ext: item.format.ext, directory: outputDirectory, reserved: reserved)
    }

    // MARK: Formátum-előzmények

    func rememberFormat(_ id: String, for sourceKind: MediaKind) {
        guard persistsPreferences else { return }
        UserDefaults.standard.set(id, forKey: "lastFormat.\(sourceKind.rawValue)")
    }

    func preferredFormat(for kind: MediaKind, source: MediaInfo) -> String? {
        let available = Formats.available(kind)
        let fallback: String
        switch kind {
        case .video: fallback = "mp4"
        case .audio: fallback = "mp3"
        case .image: fallback = "jpg"
        }
        return available.first { $0.id == fallback }?.id ?? available.first?.id
    }

    private func initialFormat(for info: MediaInfo) -> String {
        let kinds = Formats.targetKinds(for: info)
        if let last = UserDefaults.standard.string(forKey: "lastFormat.\(info.kind.rawValue)"),
           let f = Formats.byID(last), kinds.contains(f.kind), Formats.available(f.kind).contains(f) {
            return last
        }
        return preferredFormat(for: info.kind, source: info) ?? "mp4"
    }

    // MARK: Hozzáadás / eltávolítás

    private nonisolated static let extraExtensions: Set<String> = [
        "mkv", "webm", "flv", "wmv", "asf", "ts", "m2ts", "mts", "vob", "ogv", "3gp", "3g2", "rm", "rmvb", "divx", "f4v", "mxf", "dv",
        "flac", "ogg", "oga", "opus", "wma", "ape", "wv", "tta", "mka", "amr", "ac3", "dts", "mp2", "au", "caf", "aif", "aiff", "aifc",
        "webp", "avif", "jxl", "pcx", "tga", "dds", "exr", "hdr", "pbm", "pgm", "ppm", "sgi", "qoi", "jp2", "j2k",
    ]

    private nonisolated static func looksLikeMedia(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if extraExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .audiovisualContent) || type.conforms(to: .image) || type.conforms(to: .audio)
    }

    func add(urls: [URL]) {
        // Egy nagy vagy hálózati mappa bejárása hosszú lehet: ez a háttérben fut, hogy az ablak ne akadjon meg.
        guard urls.contains(where: { $0.hasDirectoryPath || Self.isDirectory($0) }) else { return append(Self.collect(urls)) }
        scanning += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let files = Self.collect(urls)
            DispatchQueue.main.async {
                self.scanning -= 1
                self.append(files)
            }
        }
    }

    private nonisolated static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// A megadott fájlok és a mappákban lévő médiafájlok, sorrendben.
    private nonisolated static func collect(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var files: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue, url.pathExtension.isEmpty || !Self.looksLikeMedia(url) {
                // Mappa: a benne lévő médiafájlok (rejtettek nélkül).
                if let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    var found: [URL] = []
                    for case let f as URL in e where Self.looksLikeMedia(f) {
                        if (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { found.append(f) }
                    }
                    files += found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                }
            } else {
                files.append(url)
            }
        }
        return files
    }

    private func append(_ files: [URL]) {
        let existing = Set(items.map { $0.url.standardizedFileURL.path })
        var seen = existing
        var added: [QueueItem] = []
        for f in files {
            let path = f.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            let item = QueueItem(url: f)
            item.model = self
            // Az elemek változásai (elemzés kész, becslés, állapot) a modellt figyelő nézeteket is frissítik
            // – pl. az alsó sáv összesítését és a Konvertálás gomb állapotát.
            itemObservers[item.id] = item.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            added.append(item)
        }
        guard !added.isEmpty else { return }
        items += added
        if selection == nil { selection = added.first?.id }
        for item in added { probe(item) }
    }

    private func probe(_ item: QueueItem) {
        let url = item.url
        probeQueue.addOperation {
            let result = Result { try MediaProbe.probe(url) }
            DispatchQueue.main.async {
                switch result {
                case .success(let info):
                    item.info = info
                    var s = ConversionSettings(formatID: self.initialFormat(for: info))
                    s.applyFormatDefaults(for: info)
                    s.normalize(for: info)
                    item.settings = s
                    item.refreshPlan()
                    item.status = .ready
                    if item.id == self.selection { self.scheduleRefine(item, delay: 0.1) } else { self.refineNextIdle() }
                case .failure(let error):
                    item.status = .unsupported(error.localizedDescription)
                }
            }
        }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96), scale: 2,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            if let image = rep?.nsImage {
                DispatchQueue.main.async { item.thumbnail = image }
            } else {
                DispatchQueue.main.async { self.fallbackThumbnail(item) }
            }
        }
    }

    /// Amit a Gyorsnézet nem ismer (pl. MKV, WebM), abból az ffmpeg készít bélyegképet.
    private func fallbackThumbnail(_ item: QueueItem) {
        let url = item.url
        let out = cacheDir.appendingPathComponent("thumb-\(item.id.uuidString).jpg")
        probeQueue.addOperation {
            guard let ffmpeg = FFTools.shared.ffmpeg else { return }
            for seek in ["1", "0"] {
                _ = Shell.run(ffmpeg, ["-v", "error", "-y", "-ss", seek, "-i", url.path, "-map", "0:v:0", "-frames:v", "1",
                                       "-vf", "scale=192:192:force_original_aspect_ratio=increase", out.path], timeout: 15)
                if let data = try? Data(contentsOf: out), let image = NSImage(data: data) {
                    DispatchQueue.main.async { item.thumbnail = image }
                    break
                }
            }
            try? FileManager.default.removeItem(at: out)
        }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L("Hozzáadás")
        panel.message = L("Válaszd ki az átalakítandó videó-, hang- vagy képfájlokat")
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let usable = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !usable.isEmpty else { return false }
        // Az összes elemet egyben, az eredeti sorrendben adjuk a listához.
        let group = DispatchGroup()
        var found: [Int: URL] = [:]
        for (i, provider) in usable.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    found[i] = url
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { self.add(urls: found.sorted { $0.key < $1.key }.map(\.value)) }
        return true
    }

    func remove(_ item: QueueItem) {
        guard item.status != .converting else { return }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items.remove(at: index)
        itemObservers[item.id] = nil
        if selection == item.id {
            selection = items.indices.contains(index) ? items[index].id : items.last?.id
        }
    }

    func removeSelected() {
        if let item = selectedItem { remove(item) }
    }

    func clear() {
        let keep = items.filter { $0.status == .converting }
        items = keep
        itemObservers = itemObservers.filter { id, _ in keep.contains { $0.id == id } }
        selection = keep.first?.id
    }

    func clearFinished() {
        items.removeAll { $0.status == .done }
        itemObservers = itemObservers.filter { id, _ in items.contains { $0.id == id } }
        if selectedItem == nil { selection = items.first?.id }
    }

    // MARK: Beállítások

    func itemSettingsChanged(_ item: QueueItem) {
        if item.id == selection { scheduleRefine(item, delay: 0.6) } else { refineNextIdle() }
    }

    /// A kijelölt fájl beállításait átveszi minden azonos típusú fájl.
    func applyToAll(from item: QueueItem) {
        guard let kind = item.info?.kind else { return }
        for other in items where other.id != item.id && !other.isBusy {
            guard let info = other.info, info.kind == kind else { continue }
            var s = item.settings.applying(to: other.settings)
            let targetKind = s.format.kind
            guard Formats.targetKinds(for: info).contains(targetKind) else { continue }
            s.normalize(for: info)
            other.settings = s
        }
    }

    func countOfKind(_ kind: MediaKind) -> Int { items.filter { $0.info?.kind == kind }.count }

    var totalEstimate: Int64 { items.filter { $0.info != nil && $0.status != .done }.reduce(0) { $0 + $1.estimate.bytes } }
    var pendingCount: Int { items.filter { $0.canConvert }.count }
    var hasRoughEstimates: Bool { items.contains { $0.canConvert && $0.estimate.precision == .rough } }

    // MARK: Becslés pontosítása

    func scheduleRefine(_ item: QueueItem, delay: Double) {
        guard item.id == selection else { return }
        cancelRefine()
        guard item.estimate.precision == .rough, !isConverting else {
            item.refining = false
            refineNextIdle()
            return
        }
        item.refining = true
        refinePending = item
        let work = DispatchWorkItem { [weak self, weak item] in
            guard let self, let item else { return }
            self.refinePending = nil
            self.runRefine(item)
        }
        refineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelRefine() {
        refineWork?.cancel()
        estimator?.cancel()
        refinePending?.refining = false
        refinePending = nil
    }

    private func runRefine(_ item: QueueItem) {
        guard let info = item.info, item.estimate.precision == .rough, !isConverting else {
            item.refining = false
            return
        }
        let generation = item.generation
        let settings = item.settings
        let plan = item.plan
        let est = SampleEstimator()
        estimator = est
        item.refining = true
        item.refineAttempted = generation
        refineRunning += 1
        let cache = cacheDir
        refineQueue.async {
            var result: SizeEstimate?
            if settings.format.kind == .image {
                autoreleasepool {
                    if let bytes = try? ImageEngine.measure(info: info, settings: settings, workDir: cache) {
                        result = SizeEstimate(bytes: bytes, precision: .exact)
                    }
                }
            } else if let spec = plan.sample {
                if let bytes = est.measure(spec: spec) { result = SizeEstimate(bytes: bytes, precision: .sampled) }
            } else if let spec = plan.copyTrim {
                if let delta = est.measureCopyTrim(spec: spec) {
                    result = SizeEstimate(bytes: max(plan.estimate.bytes + delta, 0), precision: .sampled)
                }
            }
            DispatchQueue.main.async {
                self.refineRunning -= 1
                if item.generation == generation, !item.isBusy {
                    if self.refinePending !== item { item.refining = false }
                    if let result {
                        item.estimate = result
                    } else if est.isCancelled {
                        // Csak félbeszakadt: később újra sorra kerülhet.
                        item.refineAttempted = -1
                    }
                }
                self.refineNextIdle()
            }
        }
    }

    /// Ha épp nincs más dolog, a többi fájl durva becslését is pontosítja a háttérben.
    private func refineNextIdle() {
        guard refineRunning == 0, !isConverting else { return }
        if let selected = selectedItem, selected.refining { return }
        guard let next = items.first(where: {
            $0.info != nil && $0.estimate.precision == .rough && $0.refineAttempted != $0.generation && $0.canConvert
        }) else { return }
        runRefine(next)
    }

    // MARK: Átalakítás

    func start() {
        guard !isConverting, !toolsMissing else { return }
        let pending = items.filter { $0.canConvert }
        guard !pending.isEmpty else { return }
        if outputMode == .custom, customFolder == nil {
            chooseOutputFolder()
            // Ha a mappaválasztást megszakították, ne induljon el kérdés nélkül a forrás mellé mentve.
            guard customFolder != nil else { return }
        }
        cancelRefine()
        isConverting = true
        isPaused = false
        cancelRequested = false
        pausedAt = nil
        pausedTotal = 0
        batchTotal = pending.count
        batchDone = 0
        overallProgress = 0
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                         reason: L("Médiafájlok átalakítása"))
        for item in pending {
            item.status = .waiting
            item.progress = 0
            item.speed = nil
            item.remaining = nil
            item.refining = false
            item.resultURL = nil
            item.estimateAtStart = item.estimate
            item.estimateIsLive = false
        }
        Task { await runBatch(pending) }
    }

    // Mennyi fusson egyszerre? A videókódolás önmagában kihasználja a gépet, ezért egyedül fut; a képek és a hangok
    // kódolása viszont fájlonként egy szálat használ, ezekből több mehet párhuzamosan. A képeknél a memória is korlát.
    private static let maxParallel = clamp(ProcessInfo.processInfo.activeProcessorCount - 2, 2, 8)
    private static let maxPixels = Double(ProcessInfo.processInfo.physicalMemory) / 64

    private struct Load {
        var jobs = 0
        var pixels = 0.0
        var exclusive = false
    }

    private static func load(of item: QueueItem) -> Load {
        switch item.format.kind {
        case .video:
            return Load(jobs: 1, exclusive: true)
        case .audio:
            return Load(jobs: 1)
        case .image:
            let src = item.info.map { ImageEngine.sourceSize($0) } ?? (width: 0, height: 0)
            return Load(jobs: 1, pixels: max(Double(src.width) * Double(src.height),
                                             Double(item.plan.outputWidth) * Double(item.plan.outputHeight)))
        }
    }

    private func runBatch(_ batch: [QueueItem]) async {
        var reserved = Set<String>()
        await withTaskGroup(of: Load.self) { group in
            var active = Load()
            func finished(_ l: Load) {
                active.jobs -= l.jobs
                active.pixels -= l.pixels
                if l.exclusive { active.exclusive = false }
            }
            for item in batch {
                let load = Self.load(of: item)
                while active.jobs > 0, load.exclusive || active.exclusive || active.jobs >= Self.maxParallel
                        || active.pixels + load.pixels > Self.maxPixels {
                    guard let done = await group.next() else { break }
                    finished(done)
                }
                if isPaused, !cancelRequested { await withCheckedContinuation { resumeWaiters.append($0) } }
                guard !cancelRequested, items.contains(where: { $0.id == item.id }), let info = item.info else {
                    if item.status == .waiting { item.status = .ready }
                    batchDone += 1
                    continue
                }
                let output = outputURL(for: item, reserved: reserved)
                reserved.insert(OutputNaming.key(output))
                active.jobs += load.jobs
                active.pixels += load.pixels
                active.exclusive = load.exclusive
                let runner = ConversionRunner()
                running[item.id] = Running(item: item, runner: runner, output: output)
                item.status = .converting
                group.addTask { @MainActor in
                    await self.convert(item, info: info, output: output, runner: runner)
                    return load
                }
            }
            await group.waitForAll()
        }
        isConverting = false
        isPaused = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        lastBadge = ""
        NSApp.dockTile.badgeLabel = nil
        ImageEngine.clearCache()
        if !cancelRequested, persistsPreferences {
            NSSound(named: "Glass")?.play()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        }
        refineNextIdle()
    }

    /// Eltelt idő a szünetek nélkül.
    private var activeClock: Double {
        let now = ProcessInfo.processInfo.systemUptime
        return now - pausedTotal - (pausedAt.map { now - $0 } ?? 0)
    }

    private func convert(_ item: QueueItem, info: MediaInfo, output: URL, runner: ConversionRunner) async {
        let settings = item.settings
        let started = activeClock
        let result: Result<Int64, Error> = await withCheckedContinuation { continuation in
            workQueue.async {
                let r = autoreleasepool {
                    Result {
                        try runner.run(info: info, settings: settings, output: output) { p in
                            DispatchQueue.main.async { self.progressed(item, p, started: started) }
                        }
                    }
                }
                continuation.resume(returning: r)
            }
        }
        running[item.id] = nil
        item.elapsed = activeClock - started
        item.remaining = nil
        item.estimateIsLive = false
        switch result {
        case .success(let size):
            item.progress = 1
            item.resultSize = size
            item.resultURL = output
            item.status = .done
        case .failure(let error):
            if case JobError.cancelled = error {
                item.status = .cancelled
            } else {
                item.status = .failed(error.localizedDescription)
            }
        }
        batchDone += 1
        updateOverallProgress()
    }

    private func progressed(_ item: QueueItem, _ p: JobProgress, started: Double) {
        guard item.status == .converting else { return }
        item.progress = p.fraction
        item.speed = p.speed
        let elapsed = activeClock - started
        item.remaining = (p.fraction > 0.02 && elapsed > 2 && !isPaused) ? elapsed * (1 - p.fraction) / p.fraction : nil
        // A várható méret a ténylegesen kiírt adatokból pontosodik.
        if let projected = p.projectedBytes, item.estimate.precision != .exact,
           item.estimate.precision == .rough || p.outputFraction >= 0.5 || item.estimateIsLive {
            item.estimate = SizeEstimate(bytes: projected, precision: .sampled)
            item.estimateIsLive = true
        }
        updateOverallProgress()
        updateDockBadge()
    }

    func cancel() {
        guard isConverting else { return }
        cancelRequested = true
        running.values.forEach { $0.runner.cancel() }
        wakeWaiters()
    }

    private func wakeWaiters() {
        let waiters = resumeWaiters
        resumeWaiters = []
        waiters.forEach { $0.resume() }
    }

    private var lastBadge = ""
    private func updateDockBadge() {
        let label = "\(Int(overallProgress * 100))%"
        guard label != lastBadge else { return }
        lastBadge = label
        NSApp.dockTile.badgeLabel = label
    }

    func togglePause() {
        guard isConverting else { return }
        isPaused.toggle()
        let now = ProcessInfo.processInfo.systemUptime
        if isPaused {
            pausedAt = now
        } else {
            if let pausedAt { pausedTotal += now - pausedAt }
            pausedAt = nil
        }
        running.values.forEach { $0.runner.setPaused(isPaused) }
        if !isPaused { wakeWaiters() }
    }

    /// Kilépéskor: a futó ffmpeg leállítása, a félkész kimenet és az ideiglenes fájlok törlése.
    func shutdown() {
        cancelRequested = true
        estimator?.cancel()
        for r in running.values {
            r.runner.cancel()
            try? FileManager.default.removeItem(at: r.output)
        }
        TempStore.removeAll()
    }

    /// A teljes köteg haladása. Tárolt, közzétett érték, mert az elemek haladása külön objektumokban él,
    /// és a nézetnek ennek változásáról is értesülnie kell.
    private func updateOverallProgress() {
        guard batchTotal > 0 else { overallProgress = 0; return }
        let current = running.values.reduce(0) { $0 + $1.item.progress }
        let value = min((Double(batchDone) + current) / Double(batchTotal), 1)
        if abs(value - overallProgress) >= 0.002 || value == 0 || value == 1 { overallProgress = value }
    }

    func reveal(_ item: QueueItem) {
        if let url = item.resultURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
