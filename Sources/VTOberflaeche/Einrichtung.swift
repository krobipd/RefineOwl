// Werkzeuge der App (ffmpeg, mkvmerge, dovi_tool …): nachsehen, was fehlt, und es nachinstallieren.
import Foundation
import Observation
import VTCore

@MainActor @Observable
public final class Einrichtung {
    public var werkzeuge: [WerkzeugStatus] = []
    public private(set) var brewFehlt = false
    public private(set) var zeilen: [String] = []
    /// letzte Installation gescheitert: Meldung und die letzten Zeilen von Homebrew
    public private(set) var fehler: String?
    public private(set) var details: String?
    @ObservationIgnored private var abbruch: Abbruch?
    @ObservationIgnored private var aufgabe: Task<Void, Never>?

    public var vollstaendig: Bool { werkzeuge.allSatisfy { $0.vorhanden } }

    func nachsehen() { werkzeuge = pruefeWerkzeuge(); brewFehlt = findeBrew() == nil }

    /// `danach`: true = ohne Fehler zu Ende
    func installieren(danach: @escaping @MainActor (Bool) -> Void) {
        zeilen = []; fehler = nil; details = nil
        let ab = Abbruch()
        abbruch = ab
        aufgabe = Task { @MainActor [weak self] in
            var gelungen = true
            do {
                try await Installation.ausfuehren(abbruch: ab) { zeile in Task { @MainActor in self?.neueZeile(zeile) } }
            } catch {
                gelungen = false
                if !ab.abgebrochen {   // selbst abgebrochen ist kein Fehler
                    self?.fehler = AppModell.fehlerTextAus(error); self?.details = (error as? VTFehler)?.details
                }
            }
            self?.nachsehen()   // auch nach einem Fehler: ein Teil kann schon da sein
            self?.abbruch = nil; self?.aufgabe = nil
            danach(gelungen)
        }
    }

    private func neueZeile(_ zeile: String) {
        zeilen.append(zeile); if zeilen.count > 200 { zeilen.removeFirst() }
        nachsehen()   // Liste zeigt gleich, was schon da ist
    }

    /// beendet Laden, Warten auf den Installer und brew
    func abbrechen() { abbruch?.abbrechen(); aufgabe?.cancel() }
}
