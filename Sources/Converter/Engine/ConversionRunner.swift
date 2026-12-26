import Foundation

enum OutputNaming {
    /// Olyan kimeneti útvonalat ad, amely nem ír felül létező fájlt (és a forrást sem).
    static func uniqueURL(source: URL, ext: String, directory: URL?, reserved: Set<String> = []) -> URL {
        let dir = directory ?? source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent
        let fm = FileManager.default
        var n = 1
        while true {
            let name = n == 1 ? "\(base).\(ext)" : "\(base) \(n).\(ext)"
            let url = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: url.path), !reserved.contains(key(url)) { return url }
            n += 1
        }
    }

    /// Összehasonlító kulcs: a Mac fájlrendszere nem különbözteti meg a kis- és nagybetűt, sem az ékezetek kétféle kódolását.
    static func key(_ url: URL) -> String { url.path.precomposedStringWithCanonicalMapping.lowercased() }
}

/// Egy fájl teljes átalakítása (kép vagy ffmpeg), megszakítással és hibatűrő újrapróbálással.
final class ConversionRunner: @unchecked Sendable {
    private let job = FFmpegJob()
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        job.cancel()
    }

    func setPaused(_ paused: Bool) { job.setPaused(paused) }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// Blokkoló hívás. Siker esetén a kimeneti fájl méretét adja vissza.
    func run(info: MediaInfo, settings: ConversionSettings, output: URL, tools: FFTools = .shared,
             progress: @escaping (JobProgress) -> Void) throws -> Int64 {
        let fm = FileManager.default
        let workDir = try TempStore.makeDirectory("job")
        defer { try? fm.removeItem(at: workDir) }
        let folder = output.deletingLastPathComponent()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        func cleanupOutput() { try? fm.removeItem(at: output) }
        /// A leggyakoribb, a célhelyhez kötődő hibák érthető üzenete.
        func explained(_ error: Error) -> Error {
            if case JobError.cancelled = error { return error }
            if !fm.isWritableFile(atPath: folder.path) { return JobError.failed(L("Ebbe a mappába nem lehet menteni: {1}", folder.path)) }
            let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
            if error.localizedDescription.contains("No space left on device") || (free ?? .max) < 1_000_000 {
                return JobError.failed(L("Nincs elég szabad hely a célmeghajtón."))
            }
            return error
        }

        if settings.format.kind == .image {
            do {
                progress(JobProgress(fraction: 0.1))
                let size = try ImageEngine.convert(info: info, settings: settings, output: output, tools: tools, workDir: workDir)
                if isCancelled { cleanupOutput(); throw JobError.cancelled }
                progress(JobProgress(fraction: 1, bytes: size))
                return size
            } catch {
                cleanupOutput()
                throw explained(error)
            }
        }

        guard let ffmpeg = tools.ffmpeg else { throw JobError.failed(L("Az ffmpeg nem található.")) }
        var plan = Planner.plan(info: info, settings: settings, output: output, tools: tools, workDir: workDir)
        guard !plan.passes.isEmpty else {
            throw JobError.failed(plan.notes.first ?? L("Ez az átalakítás nem hajtható végre."))
        }
        do {
            try job.run(ffmpeg: ffmpeg, passes: plan.passes, duration: plan.outputDuration, progress: progress)
        } catch JobError.cancelled {
            cleanupOutput()
            throw JobError.cancelled
        } catch {
            cleanupOutput()
            // Felirat vagy borító okozhat hibát: ezek nélkül még egyszer megpróbáljuk.
            guard plan.hasExtras, !isCancelled else { throw explained(error) }
            plan = Planner.plan(info: info, settings: settings, output: output, tools: tools, workDir: workDir, safeMode: true)
            do {
                try job.run(ffmpeg: ffmpeg, passes: plan.passes, duration: plan.outputDuration, progress: progress)
            } catch {
                cleanupOutput()
                throw explained(error)
            }
        }
        let size = (try? fm.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            cleanupOutput()
            throw JobError.failed(L("A kimeneti fájl üres maradt."))
        }
        return size
    }
}
