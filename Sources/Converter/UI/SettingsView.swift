import SwiftUI
import AppKit

/// Beállítások ablak (⌘,).
struct SettingsView: View {
    @ObservedObject private var language = LanguageManager.shared
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        Form {
            Section {
                Picker(L("Nyelv"), selection: Binding(get: { language.override }, set: { language.select($0) })) {
                    Text(L("A rendszer nyelve ({1})", LanguageManager.systemLanguageName(override: language.override)))
                        .tag(AppLanguage?.none)
                    Divider()
                    ForEach(AppLanguage.allCases) { Text($0.nativeName).tag(AppLanguage?.some($0)) }
                }
            } footer: {
                if language.current != language.launched {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("A menüsor és a fájlválasztó ablak az alkalmazás újraindítása után vált nyelvet."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L("Újraindítás")) { Relauncher.relaunch() }
                            .disabled(model.isConverting)
                            .help(L("A fájllista az újraindításkor kiürül."))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .navigationTitle(L("Beállítások"))
        .environment(\.locale, language.current.locale)
    }
}

enum Relauncher {
    /// Az app új példányának elindítása a jelenlegi kilépése után.
    @MainActor static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$2\"", "sh",
                       "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        guard (try? p.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}

extension LanguageManager {
    /// A rendszer nyelvének neve akkor is, ha épp saját nyelv van beállítva (az az AppleLanguages kulcsot felülírja).
    nonisolated static func systemLanguageName(override: AppLanguage?) -> String {
        guard override != nil else { return systemLanguage().nativeName }
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
        return AppLanguage.best(for: global ?? []).nativeName
    }
}
