// Ein Film der Liste und sein Stand.
import Foundation
import AppKit
import Observation
import VTCore

/// Stand eines Eintrags. Teil 1 = vorbereiten (Einlesen + Sichern, Neben-Strang), Teil 2 = kodieren (Hardware-Strang),
/// Teil 3 = abschliessen (Neben-Strang).
public enum EintragStand: Equatable {
    case analyse, bereit, einlesen, vorbereitet, kodieren, kodiert, abschluss, fertig
    case problem(Problem)
    public var laeuft: Bool { [.einlesen, .kodieren, .abschluss].contains(self) }
    /// fertig oder Problem (nichts mehr in Arbeit). Probleme bleiben in der Liste, bis man sie entfernt.
    public var erledigt: Bool { if case .problem = self { return true }; return self == .fertig }
    public var istProblem: Bool { if case .problem = self { return true }; return false }
    public var problem: Problem? { if case .problem(let p) = self { return p }; return nil }
}

public enum StapelStand: Equatable { case ruht, laeuft, haeltAn, angehalten(String) }

/// Filter der Zaehlerzeile im Status
public enum ListenFilter: String, CaseIterable { case fertig, laeuft, vorbereitet, wartet, probleme }

@MainActor @Observable
public final class Eintrag: Identifiable {
    public let id = UUID()
    public private(set) var quelle: URL
    func quelleUmlenken(_ u: URL) { quelle = u }
    public var stand: EintragStand = .analyse
    public var analyseText = String(localized: "wartet auf die Analyse")
    public var analyseAnteil = 0.0              // Fortschritt der Analyse 0...1 (Balken)
    public var zielErsetzen = false             // "Ersetzen" gewaehlt: eine vorhandene Zieldatei wird ersetzt (sonst nie)
    public var zielName: String?                // "Beide behalten": freier Name wie im Finder statt "<Film><Zusatz>.mkv"
    public var info: FilmInfo?
    public var vorschau: NSImage?
    public var staerke = 0.55
    public var stufe = Stufe.auto               // Entrauschen laut Preset (Anzeige)
    public var quelleBlieb = false              // Papierkorb gewuenscht, ging auf diesem Laufwerk aber nicht
    public var zielGroesse = (0, 0)
    public var dvPlan: DVErzeugung?
    public var zielDatei: URL?
    public var zielHinweis: String?             // Ziel gibt es schon / doppelt / Zielordner ungeeignet (beim Start uebersprungen)
    public var zielWarnung: String?             // Hinweis ohne Ueberspringen (Ziel FAT32: Dateien ueber 4 GB gehen nicht)
    public var zielHinweisArt: FehlerArt = .zielVorhanden
    @ObservationIgnored var wartegrundProtokolliert = false
    public var lauf = Laufstatus()
    public var ergebnisZiel: URL?
    public var ergebnisBytes: Int64 = 0
    public var ergebnisSekunden = 0.0
    public var protokollPfad: String?
    public var schaetzBilder = 0
    public var klasse = Klasse.uhd
    public var quelleSpeicher: Speicher?        // beim Analysieren ermittelt (Name/Art/Kennung fuer Meldungen, Wiederfinden)
    public var zielSpeicher: Speicher?          // Speicher des Zielordners (im Hintergrund ermittelt)
    @ObservationIgnored var analyse: Kodierer?
    @ObservationIgnored var kodierer: Kodierer?
    @ObservationIgnored var arbeit: Arbeit?
    @ObservationIgnored var abbruch = Abbruch()
    @ObservationIgnored var quellBytes: Int64 = 0
    @ObservationIgnored var videoBytes: Int64 = 0     // video.mov vor dem Kodieren (fuer Kodat/Video-Verhaeltnis)
    @ObservationIgnored var kodatEnde: Int64 = 0      // Kodat nach Teil 2 (Platz fuer den Abschluss)
    @ObservationIgnored var verwerfen = false         // Vorab-Eingelesenes wird verworfen (Platz) -> zurueck auf "bereit"
    /// "Aus der Liste nehmen" mitten in der Arbeit: sein Schritt wird abgebrochen, das Ende des Schritts nimmt ihn heraus
    public internal(set) var wirdEntfernt = false
    @ObservationIgnored var partDatei: String?        // .part-Datei des laufenden/abgebrochenen Verschiebens (im Listenstand)
    public var zielFrageAus = false                   // Frage "Zieldatei gibt es schon" mit Abbrechen geschlossen (kommt beim Start wieder)
    public init(quelle: URL) { self.quelle = quelle }
    /// Film liegt am Ziel
    func fertigMelden(_ erg: Kodierer.Ergebnis) {
        ergebnisZiel = URL(fileURLWithPath: erg.ziel, isDirectory: false); ergebnisBytes = erg.bytes; ergebnisSekunden = erg.sekunden
        lauf.schrittStoppen()
        lauf.fertig = true
        stand = .fertig
    }
    public var name: String { quelle.lastPathComponent }
    public var bilder: Int { lauf.gesamt > 0 ? lauf.gesamt : schaetzBilder }
}
