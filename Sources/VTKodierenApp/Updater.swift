// Updates mit Sparkle: einmal am Tag auf GitHub suchen, im Hintergrund laden, beim Beenden einspielen. Die Liste der Fassungen
// (appcast.xml) haengt an jedem Release, jede Fassung ist mit einem eigenen Schluessel signiert (release/appcast.sh).
import Foundation
import Sparkle
import VTCore
import VTOberflaeche

@MainActor
final class Updater: NSObject, SPUUpdaterDelegate {
    private let m: AppModell
    private var sparkle: SPUStandardUpdaterController!
    private var abgelehnt = false   // Suche waehrend des Kodierens abgelehnt -> nachholen, sobald die Liste ruht

    init(_ modell: AppModell) {
        m = modell
        super.init()
        sparkle = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        let u = sparkle.updater
        m.updates.automatisch = u.automaticallyChecksForUpdates
        // ein Schalter fuer beides: suchen und einspielen
        m.updates.schalten = { u.automaticallyChecksForUpdates = $0; u.automaticallyDownloadsUpdates = $0 }
        m.updates.suchen = { [weak self] in self?.sparkle.checkForUpdates(nil) }
        m.updates.nachholen = { [weak self] in
            guard let self = self, self.abgelehnt else { return }
            self.abgelehnt = false
            DispatchQueue.main.async { u.checkForUpdatesInBackground() }
        }
    }

    /// Von selbst sucht die App nicht, waehrend sie kodiert. Wer im Menue "Nach Updates suchen" waehlt, bekommt immer eine Antwort.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard updateCheck != .updates, m.laeuftNoch else { return }
        abgelehnt = true
        throw NSError(domain: "app.refineowl.updates", code: 1, userInfo: [NSLocalizedDescriptionKey: "RefineOwl kodiert gerade"])
    }

    /// geladen und geprueft; eingespielt wird beim Beenden
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        m.updates.geladen = item.displayVersionString
        return false
    }

    /// Testschalter VT_TEST_FEED: andere Adresse fuer den Update-Test (tests/update.sh). Ohne gueltige Signatur wird nichts eingespielt.
    func feedURLString(for updater: SPUUpdater) -> String? { Testschalter.wert("FEED") }
}
