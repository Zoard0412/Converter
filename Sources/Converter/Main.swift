import Foundation
import SwiftUI

@main
enum Main {
    static func main() {
        // Parancssori diagnosztika (--probe, --formats, --convert, --selftest, --render-preview); különben a felület indul.
        // A „--lang <kód>” bármelyikhez hozzáadható: mentés nélkül, csak erre a futásra szól.
        var args = CommandLine.arguments
        if let i = args.firstIndex(of: "--lang"), i + 1 < args.count {
            if let lang = AppLanguage(rawValue: args[i + 1]) { Localizer.current = lang }
            args.removeSubrange(i...(i + 1))
        }
        if CLI.handle(args) { return }
        ConverterApp.main()
    }
}
