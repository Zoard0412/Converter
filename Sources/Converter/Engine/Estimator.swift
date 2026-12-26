import Foundation

/// A méretbecslés pontosítása: a kódolás néhány rövid szakaszát ténylegesen lefuttatja
/// a végleges beállításokkal, és ebből vetíti ki a teljes fájl méretét.
final class SampleEstimator: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        lock.unlock()
        if let p, p.isRunning { p.terminate() }
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Másolásos vágás: megkeresi a kezdőpont előtti kulcsképkockát, és visszaadja, hány bájttal
    /// tér el a kimenet a durva becsléstől. Blokkoló hívás.
    func measureCopyTrim(spec: CopyTrimSpec, tools: FFTools = .shared) -> Int64? {
        guard let ffprobe = tools.ffprobe else { return nil }
        let from = max(0, spec.start - 30)
        let res = Shell.run(ffprobe, ["-v", "error", "-select_streams", "\(spec.streamIndex)", "-skip_frame", "nokey",
                                      "-show_entries", "frame=pts_time", "-of", "csv=p=0",
                                      "-read_intervals", String(format: "%.3f%%%.3f", from, spec.start + 0.02), spec.url.path],
                            timeout: 30, qos: .utility) { [weak self] p in
            guard let self else { return }
            self.lock.lock()
            self.process = p
            self.lock.unlock()
        }
        lock.lock()
        process = nil
        lock.unlock()
        if isCancelled { return nil }
        guard res.ok else { return nil }
        let times = res.out.split(whereSeparator: { $0 == "\n" || $0 == "," }).compactMap { Double($0) }
            .filter { $0 <= spec.start + 0.02 }
        // Ha a 30 mp-es ablakban nincs kulcsképkocka, a legrosszabb esettel számolunk.
        let extra = times.max().map { max(spec.start - $0, 0) } ?? min(spec.start, 30)
        return Int64((extra - spec.assumedExtra) * spec.bytesPerSecond)
    }

    /// Blokkoló hívás. A teljes kimenet becsült méretét adja vissza bájtban.
    func measure(spec: SampleSpec, tools: FFTools = .shared) -> Int64? {
        guard let ffmpeg = tools.ffmpeg, spec.clipDuration > 0.05 else { return nil }
        let dur = spec.clipDuration

        // Mennyi anyagot kódoljunk? A hang olcsó, abból sokat; a videóból a számítási kerethez mérten.
        let cheap = spec.costPerSecond < 0.05
        var total = cheap ? max(60, dur * 0.25) : clamp(dur * 0.06, 4, 20)
        total = min(total, 30 / spec.costPerSecond)
        total = max(total, 0.8)
        var count = cheap ? (dur < 90 ? 3 : 6)
            : (dur < 8 ? 1 : dur < 40 ? 2 : dur < 300 ? 3 : dur < 1800 ? 4 : 5)
        if total / Double(count) < 1.2 { count = max(1, Int(total / 1.2)) }
        var length = total / Double(count)
        var whole = false
        // Rövid klipnél (ha a számítási keretbe belefér) a teljes anyag lekódolása adja a legjobb becslést.
        let affordable = dur * spec.costPerSecond <= 20
        if length * Double(count) >= dur * 0.9 || (affordable && dur <= max(total * 2.5, 12)) {
            // Rövid klip: az egészet lekódoljuk, így a becslés gyakorlatilag pontos.
            count = 1
            length = dur
            whole = true
        }
        // A minták elején mindig kulcsképkocka áll, a valós folyamban ritkábban: ezt korrigáljuk.
        var bias = 1.0
        if !whole, spec.keyframeWeight > 0, spec.fps > 0 {
            let n = length * spec.fps
            bias = (n + spec.keyframeWeight * n / 150) / (n + spec.keyframeWeight)
        }

        guard let dir = try? TempStore.makeDirectory("sample") else { return nil }
        defer { try? FileManager.default.removeItem(at: dir) }

        var bytes = 0.0, seconds = 0.0
        for i in 0..<count {
            if isCancelled { return nil }
            let start = count == 1 && length >= dur ? spec.clipStart
                : spec.clipStart + (dur - length) * (Double(i) + 0.5) / Double(count)
            let out = dir.appendingPathComponent("s\(i).\(spec.fileExtension)")
            let res = Shell.run(ffmpeg, spec.makeArgs(start, length, out), timeout: 90, qos: .utility) { [weak self] p in
                guard let self else { return }
                self.lock.lock()
                self.process = p
                let stop = self.cancelled
                self.lock.unlock()
                if stop { p.terminate() }
            }
            lock.lock()
            process = nil
            lock.unlock()
            if isCancelled { return nil }
            guard res.ok, let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.doubleValue,
                  size > 0 else { continue }
            bytes += size
            seconds += length
        }
        guard seconds > 0 else { return nil }
        let sampled = bytes / seconds * dur * bias
        return Int64((sampled + spec.fixedBytes) * spec.overheadFactor)
    }
}
