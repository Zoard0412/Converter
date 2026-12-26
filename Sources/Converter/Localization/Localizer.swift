import Foundation
import SwiftUI

/// A felület nyelvei. Új nyelvhez: új eset ide, új oszlop a `Translations.rows` táblába, és egy Resources/<kód>.lproj mappa.
enum AppLanguage: String, CaseIterable, Identifiable {
    // A sorrend megegyezik a fordítási tábla oszlopaival.
    case hu, en, de, fr, es, it, pl, ro
    var id: String { rawValue }

    /// A nyelv neve a saját nyelvén (a választóban mindig így jelenik meg).
    var nativeName: String {
        switch self {
        case .hu: "Magyar"
        case .en: "English"
        case .de: "Deutsch"
        case .fr: "Français"
        case .es: "Español"
        case .it: "Italiano"
        case .pl: "Polski"
        case .ro: "Română"
        }
    }

    var locale: Locale {
        switch self {
        case .hu: Locale(identifier: "hu_HU")
        case .en: Locale(identifier: "en_US")
        case .de: Locale(identifier: "de_DE")
        case .fr: Locale(identifier: "fr_FR")
        case .es: Locale(identifier: "es_ES")
        case .it: Locale(identifier: "it_IT")
        case .pl: Locale(identifier: "pl_PL")
        case .ro: Locale(identifier: "ro_RO")
        }
    }

    /// A nyelvi beállítások közül az első támogatott; ha egyik sem az, angol.
    static func best(for preferences: [String]) -> AppLanguage {
        for p in preferences {
            let code = p.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
            if let match = AppLanguage(rawValue: code) { return match }
        }
        return .en
    }
}

/// A fordítás szálbiztos magja: a háttérszálakon futó tervező és futtató is ezt használja.
enum Localizer {
    private static let lock = NSLock()
    private static var language: AppLanguage = LanguageManager.storedLanguage()

    static var current: AppLanguage {
        get { lock.lock(); defer { lock.unlock() }; return language }
        set { lock.lock(); language = newValue; lock.unlock() }
    }

    private static let table: [String: [String]] = Dictionary(Translations.rows.map { ($0[0], $0) }, uniquingKeysWith: { a, _ in a })

    static func text(_ key: String, in lang: AppLanguage? = nil) -> String {
        let column = AppLanguage.allCases.firstIndex(of: lang ?? current) ?? 0
        guard let row = table[key], row.indices.contains(column) else { return key }
        return row[column]
    }

    /// Egy már lefordított, paraméter nélküli szöveg átültetése másik nyelvre (pl. eltárolt hibaüzenet).
    static func retranslate(_ text: String, from: AppLanguage, to: AppLanguage) -> String {
        guard let a = AppLanguage.allCases.firstIndex(of: from), let b = AppLanguage.allCases.firstIndex(of: to),
              let row = Translations.rows.first(where: { $0[a] == text }) else { return text }
        return row[b]
    }

    /// A tábla ellenőrzése: hiányzó oszlop, üres szöveg, ismétlődő kulcs, eltérő helyőrzők.
    static func validate() -> [String] {
        var problems: [String] = [], seen = Set<String>()
        func marks(_ s: String) -> [String] { (1...9).map { "{\($0)}" }.filter { s.contains($0) } }
        for row in Translations.rows {
            if row.count != AppLanguage.allCases.count { problems.append("oszlopszám (\(row.count)): \(row[0])"); continue }
            if !seen.insert(row[0]).inserted { problems.append("ismétlődő kulcs: \(row[0])") }
            for (lang, t) in zip(AppLanguage.allCases, row) {
                if t.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("üres (\(lang)): \(row[0])") }
                if marks(t) != marks(row[0]) { problems.append("helyőrző (\(lang)): \(row[0])") }
            }
        }
        return problems
    }
}

/// Lefordított szöveg. A kulcs a magyar szöveg; a `{1}`, `{2}`… helyére az argumentumok kerülnek.
func L(_ key: String, _ args: Any...) -> String {
    var result = Localizer.text(key)
    for (i, arg) in args.enumerated() {
        result = result.replacingOccurrences(of: "{\(i + 1)}", with: "\(arg)")
    }
    return result
}

/// A választott nyelv tárolása és élő váltása. nil = a rendszer nyelve.
@MainActor
final class LanguageManager: ObservableObject {
    static let shared = LanguageManager()
    private nonisolated static let key = "appLanguage"

    @Published private(set) var override: AppLanguage?
    @Published private(set) var current: AppLanguage
    /// Amilyen nyelven a rendszer által rajzolt részek (menüsor, fájlválasztó) elindultak.
    let launched: AppLanguage

    private init() {
        override = UserDefaults.standard.string(forKey: Self.key).flatMap(AppLanguage.init(rawValue:))
        current = Localizer.current
        launched = AppLanguage.best(for: Bundle.main.preferredLocalizations)
        // A macOS-ben menet közben átállított rendszernyelvet is követjük.
        NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LanguageManager.shared.refresh() }
        }
    }

    nonisolated static func systemLanguage() -> AppLanguage {
        // Saját nyelv nélkül az AppleLanguages a rendszerbeállítást adja (az alkalmazásonkénti macOS-beállítással együtt).
        AppLanguage.best(for: UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages)
    }

    nonisolated static func storedLanguage() -> AppLanguage {
        UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) ?? systemLanguage()
    }

    func select(_ language: AppLanguage?) {
        let d = UserDefaults.standard
        if let language {
            d.set(language.rawValue, forKey: Self.key)
            // Ettől lesz a következő indításkor a menüsor és a fájlválasztó is ezen a nyelven.
            d.set([language.rawValue], forKey: "AppleLanguages")
        } else {
            d.removeObject(forKey: Self.key)
            d.removeObject(forKey: "AppleLanguages")
        }
        override = language
        refresh()
    }

    /// Diagnosztika: nyelv beállítása mentés nélkül.
    func preview(_ language: AppLanguage) {
        override = language
        apply(language)
    }

    private func refresh() { apply(override ?? Self.systemLanguage()) }

    private func apply(_ language: AppLanguage) {
        let old = Localizer.current
        guard language != old || language != current else { return }
        Localizer.current = language
        AppModel.shared.languageChanged(from: old, to: language)
        current = language
    }
}
