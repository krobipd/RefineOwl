// Analyse der Filme: im Hintergrund, nacheinander, eigene Abbruch-Gruppe.
import Foundation
import AppKit
import VTCore

extension AppModell {
    // --- Analyse (im Hintergrund, nacheinander, eigene Abbruch-Gruppe) ------------------------------------------

    func analyseWeiter() {
        guard analyseLaeuft == nil, !messungBlockiert, let e = liste.first(where: { $0.stand == .analyse }) else { return }
        analyseLaeuft = e.id
        e.analyseText = AppModell.analyseText(.quelle, 0, 0); e.analyseAnteil = 0
        var o = Optionen()
        o.stufe = .auto   // Rauschen immer messen, damit "Auto" sofort einen Wert zeigt
        o.tempBasis = AppModell.tempBasis
        // Fortschritt ueber den Meldeweg des Ablaufs (bis 1.3.0 las die App dafuer deutsche Protokollzeilen aus)
        // weak schon hier: erst im Task hielte Eintrag -> Kodierer -> Protokoll -> Eintrag den Film bis zum Beenden im Speicher
        let prot = Protokoll(pfad: nil, aufEreignis: { [weak e] ev in
            guard case .analyse(let teil, let stelle, let von, let erledigt, let gesamt) = ev else { return }
            Task { @MainActor in
                e?.analyseText = AppModell.analyseText(teil, stelle, von)
                e?.analyseAnteil = gesamt > 0 ? min(1, Double(erledigt) / Double(gesamt)) : 0
            }
        })
        let k = Kodierer(quelle: e.quelle.path, optionen: o, protokoll: prot, vtenc: vtenc, version: AppModell.fassung, stamp: AppModell.stempel())
        k.analyseMitVorschau = true; k.nurMessen = true
        let pfad = e.quelle.path, zwischen = o.tempBasis, ab = Abbruch(), zielOrdnerPfad = zielDatei(e).deletingLastPathComponent().path, id = e.id
        analyseAbbruch = ab
        Task { @MainActor [weak self] in
            do {
                // keine eigenen Zeitgrenzen: gewartet wird, solange macOS wartet; "Aus der Liste nehmen" beendet das Warten sofort
                let (f, bild, sp, zs) = try await imEigenenFaden { () -> (Fakten, NSImage?, Speicher?, Speicher?) in
                    let (f, _) = try ab.fuer { try k.analysiere() }
                    let gesamt = analyseTeilschritte(dauer: f.dauer, rauschen: true, vorschau: true)
                    prot.melde(.analyse(.vorschau, stelle: 0, von: 0, erledigt: gesamt - 1, gesamt: gesamt))
                    let bild = ab.fuer { Vorschau.bild(pfad, f, zwischen: zwischen) }
                    guard let sp = warteAuf(ab, { Speicher.von(pfad) }), let zs = warteAuf(ab, { Speicher.von(zielOrdnerPfad) }) else {
                        throw VTFehler("abgebrochen", art: .abgebrochen)
                    }
                    return (f, bild, sp, zs)
                }
                guard let self = self, self.analyseLaeuft == id else { return }   // entfernt: spaetes Ergebnis verwerfen
                e.analyse = k; e.vorschau = bild; e.quellBytes = f.bytes   // Groesse aus der Analyse (keine eigene Abfrage)
                e.quelleSpeicher = sp; e.zielSpeicher = zs ?? e.zielSpeicher
                e.stand = .bereit
                self.planen(e)
                self.analyseFertig(e)
            } catch {
                guard let self = self, self.analyseLaeuft == id else { return }   // entfernt: spaetes Ergebnis verwerfen
                // beim Beenden abgebrochen: beim naechsten Start neu analysieren, kein Problem-Eintrag
                if ab.abgebrochen { e.stand = .analyse; self.analyseLaeuft = nil; self.speichern(); return }
                // Speicherfehler oder Programmfehler steht schon im Fehler (Fehlermeldung von macOS, Tabelle Speicherfehler)
                var f = VTFehler.aus(error); f.schritt = .analyse
                let name = e.quelleSpeicher?.name ?? e.quelle.deletingLastPathComponent().lastPathComponent
                e.stand = .problem(Problem.aus(f, erhalten: .nichts, speicher: name))
                self.analyseFertig(e)
            }
        }
    }

    func analyseFertig(_ e: Eintrag) {
        analyseLaeuft = nil
        if zustand == .analysiere && liste.count == 1 {
            if case .problem(let p) = e.stand { fehlerText = p.titel; fehlerProtokoll = nil; zustand = .fehler } else { zustand = .auswahl }
        } else if zustand == .analysiere {
            zustand = .auswahl
        }
        pruefeZiele()
        speichern()
        analyseWeiter()
        planeWeiter()
    }

    /// Text zum Teil der Analyse (Zeile unter dem Fortschrittsbalken)
    static func analyseText(_ teil: AnalyseTeil, _ stelle: Int, _ von: Int) -> String {
        switch teil {
        case .quelle: return String(localized: "Spuren und Format werden gelesen")
        case .balken: return String(localized: "Schwarze Balken: Stelle \(stelle) von \(von)")
        case .rauschen: return String(localized: "Rauschen: Stelle \(stelle) von \(von)")
        case .vorschau: return String(localized: "Vorschaubild wird erstellt")
        }
    }
}
