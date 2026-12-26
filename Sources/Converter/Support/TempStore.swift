import Foundation

/// Az app összes ideiglenes fájlja egyetlen, folyamatonkénti mappában: kilépéskor egyben törölhető,
/// egy váratlan leállás maradványát pedig a következő indulás takarítja el.
enum TempStore {
    private static let prefix = "converter-tmp-"

    static let root: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Új, üres munkamappa.
    static func makeDirectory(_ name: String) throws -> URL {
        let url = root.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func removeAll() { try? FileManager.default.removeItem(at: root) }

    /// Már nem futó példányok mappáinak törlése.
    static func removeStale() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? [] {
            guard let p = [prefix, "converter-cache-"].first(where: { name.hasPrefix($0) }),
                  let pid = pid_t(name.dropFirst(p.count)), pid > 0,
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(name))
        }
    }
}
