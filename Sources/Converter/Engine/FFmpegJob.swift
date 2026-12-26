import Foundation

struct JobProgress {
    var fraction: Double = 0
    var speed: Double?
    var seconds: Double = 0
    var bytes: Int64 = 0
    /// Az utolsó menet haladása (0…1) – a kiírt bájtokból ebből vetíthető előre a végső méret.
    var outputFraction: Double = 0

    /// A végső fájlméret előrevetítése az eddig kiírt adatokból.
    var projectedBytes: Int64? {
        guard bytes > 0, outputFraction >= 0.08 else { return nil }
        return Int64(Double(bytes) / outputFraction)
    }
}

enum JobError: LocalizedError {
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: L("Megszakítva")
        case .failed(let m): m
        }
    }
}

/// Egy vagy több ffmpeg-menet futtatása folyamatjelzéssel, megszakítással és szüneteltetéssel.
final class FFmpegJob: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var paused = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        let wasPaused = paused
        lock.unlock()
        if wasPaused { _ = p?.resume() }
        if let p, p.isRunning { p.terminate() }
    }

    func setPaused(_ value: Bool) {
        lock.lock()
        let p = process
        let changed = paused != value
        paused = value
        lock.unlock()
        guard changed, let p, p.isRunning else { return }
        _ = value ? p.suspend() : p.resume()
    }

    /// Blokkoló hívás – háttérszálról kell indítani.
    func run(ffmpeg: URL, passes: [[String]], duration: Double, progress: @escaping (JobProgress) -> Void) throws {
        for (index, args) in passes.enumerated() {
            if isCancelled { throw JobError.cancelled }
            try runPass(ffmpeg: ffmpeg, args: args, duration: duration, index: index, count: passes.count, progress: progress)
        }
    }

    private func runPass(ffmpeg: URL, args: [String], duration: Double, index: Int, count: Int,
                         progress: @escaping (JobProgress) -> Void) throws {
        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice

        do {
            try p.run()
        } catch {
            throw JobError.failed(L("Az ffmpeg nem indítható: {1}", error.localizedDescription))
        }
        lock.lock()
        process = p
        let stopNow = cancelled, startPaused = paused
        lock.unlock()
        // A szünet két menet közé is eshet: ilyenkor az új menet is állva indul.
        if stopNow { p.terminate() } else if startPaused { _ = p.suspend() }

        // A hibakimenetet külön szálon gyűjtjük, hogy ne teljen be a cső.
        final class Box: @unchecked Sendable { var data = Data() }
        let errBox = Box()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        var buffer = Data()
        var current = JobProgress()
        let handle = outPipe.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let line = String(data: lineData, encoding: .utf8) else { continue }
                let parts = line.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces)
                let value = parts[1].trimmingCharacters(in: .whitespaces)
                switch key {
                case "out_time_us", "out_time_ms":
                    if let us = Double(value), us >= 0 { current.seconds = us / 1_000_000 }
                case "total_size":
                    if let b = Int64(value) { current.bytes = b }
                case "speed":
                    current.speed = Double(value.replacingOccurrences(of: "x", with: ""))
                case "progress":
                    let inPass = duration > 0 ? clamp(current.seconds / duration, 0, 1) : 0
                    current.fraction = (Double(index) + (value == "end" ? 1 : inPass)) / Double(count)
                    current.outputFraction = index == count - 1 ? inPass : 0
                    progress(current)
                default:
                    break
                }
            }
        }
        p.waitUntilExit()
        group.wait()
        lock.lock()
        process = nil
        let wasCancelled = cancelled
        lock.unlock()

        if wasCancelled { throw JobError.cancelled }
        if p.terminationStatus != 0 {
            let text = String(decoding: errBox.data, as: UTF8.self)
            let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let message = lines.suffix(3).joined(separator: " · ")
            throw JobError.failed(message.isEmpty ? L("Az ffmpeg hibával állt le ({1}).", p.terminationStatus) : message)
        }
    }
}
