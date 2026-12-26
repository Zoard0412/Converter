import Foundation

struct ProcessResult {
    let status: Int32
    let stdout: Data
    let stderr: Data

    var out: String { String(decoding: stdout, as: UTF8.self) }
    var err: String { String(decoding: stderr, as: UTF8.self) }
    var ok: Bool { status == 0 }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}

enum Shell {
    /// Lefuttat egy programot és megvárja a végét. Mindkét kimenetet párhuzamosan olvassa,
    /// így nagy kimenetnél sem akad el a cső.
    @discardableResult
    static func run(
        _ exe: URL,
        _ args: [String],
        timeout: TimeInterval? = nil,
        qos: QualityOfService = .userInitiated,
        register: ((Process) -> Void)? = nil
    ) -> ProcessResult {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        p.qualityOfService = qos
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice

        do {
            try p.run()
        } catch {
            return ProcessResult(status: -1, stdout: Data(), stderr: Data(error.localizedDescription.utf8))
        }
        register?(p)

        let outBox = DataBox(), errBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        var timer: DispatchWorkItem?
        if let timeout {
            let work = DispatchWorkItem { if p.isRunning { p.terminate() } }
            timer = work
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: work)
        }
        p.waitUntilExit()
        timer?.cancel()
        group.wait()
        return ProcessResult(status: p.terminationStatus, stdout: outBox.data, stderr: errBox.data)
    }
}
