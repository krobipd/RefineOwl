// Zustand der App (ein Fenster, das umschaltet): Werkzeugpruefung -> Quelle(n) -> Auswahl -> Status -> Fertig.
// Hier stehen der Zustand selbst, Start und Ende eines Laufs. Was die App tut, steht je Thema in einer eigenen Datei:
//   ModellQuellen   Filme aufnehmen, entfernen, ordnen          ModellLauf      Starten, Anhalten, Abbrechen, Beenden, Takt
//   ModellAnalyse   Filme im Hintergrund analysieren            ModellPlaner    was als Naechstes beginnen kann
//   ModellZiele     Plan je Film, Zielordner und Zieldatei      ModellTeile     Einlesen, Kodieren, Abschliessen, Fehler
//   ModellProbleme  Knoepfe einer Problem-Meldung               ModellZeiten    Restzeit und Anteile fortschreiben
// Eigene Bausteine mit eigenem Zustand: Einrichtung (Werkzeuge), Zielpruefung, Platzrechnung, Zeitschaetzung, GespeicherteListe.
import Foundation
import AppKit
import Observation
import UserNotifications
import VTCore

public enum Zustand: Equatable { case pruefe, fehlt, installiere, bereit, analysiere, auswahl, kodiere, fertig, fehler }

@MainActor @Observable
public final class AppModell {
    public var zustand: Zustand = .pruefe
    /// Werkzeuge (ffmpeg, mkvmerge …) und ihre Installation
    public let einrichtung = Einrichtung()
    public var liste: [Eintrag] = []
    public var auswahlID: UUID?
    public var stapel: StapelStand = .ruht {
        didSet {   // angehaltene Zeit nicht zur Gesamtdauer zaehlen
            if case .angehalten = stapel { if pauseSeit == nil { pauseSeit = Date() } }
            else if let p = pauseSeit { pausenzeit += Date().timeIntervalSince(p); pauseSeit = nil }
        }
    }
    public var filter: ListenFilter?
    // Presets und Einstellungen (Presets.swift, Einstellwerte.swift)
    var bestand = PresetBestand.laden()
    var abweichung: [Aufloesung: Abweichung] = [:]
    var ansichtWahl: Aufloesung?
    public var werte = Einstellwerte.laden() {
        didSet {
            guard werte != oldValue else { return }
            werte.sichern()
            // Filme, die nur an der Sprache scheiterten, bekommen eine neue Chance
            for e in liste where e.stand.problem?.art == .tonSprache { e.stand = e.analyse?.fakten != nil ? .bereit : .analyse }
            planeAlle(); analyseWeiter()
            if zustand == .fehler && liste.contains(where: { !$0.stand.erledigt }) { zustand = .auswahl }
        }
    }
    /// kurzer Hinweis als Meldungsfenster (z. B. ungeeigneter Ordner)
    public var meldung: String?
    /// dasselbe im Einstellungsfenster
    public var einstellungsMeldung: String?
    /// Messwert eines Chips, den die Tempo-Liste noch nicht kennt: Frage "teilen?" (einmal je Chip, nach dem Ende der Liste)
    public var chipFrage: TempoMessung?
    /// Updates: die App haengt hier Sparkle ein (vtvorschau und Tests kommen ohne aus)
    public let updates = Updates()
    /// gewaehlter Reiter im Einstellungsfenster ("Presets bearbeiten …" springt dorthin)
    public var reiter = EinstellungsReiter.allgemein
    public var bearbeitetesPreset: String?
    /// Fassung der App (Protokolle)
    static let fassung = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "(Entwicklung)"
    /// nil = neben der Quelle. Jeder Wechsel setzt "Ersetzen"/"Beide behalten" zurueck (galten fuer eine Datei im alten Ordner)
    public var zielOrdner: URL? { didSet { if oldValue != zielOrdner { zielEntscheidungenZuruecksetzen() } } }
    public var alsStandard = false
    public var fehlerText = ""
    public var fehlerProtokoll: String?
    public var abbrechenFrage = false
    public var jetzt = Date()
    public var stapelStart = Date()
    /// Speicher, die gerade nicht erreichbar sind (Kennung -> Speicher): Filme davon werden nicht eingelesen, bis man
    /// fortsetzt; alle anderen laufen weiter (nur betroffene Filme warten)
    public var gesperrteSpeicher: [String: Speicher] = [:]
    /// Film, dessen Problem-Meldung als Blatt offen ist
    public var problemBlattID: UUID?
    public var problemBlattEintrag: Eintrag? { problemBlattID.flatMap { id in liste.first { $0.id == id } } }
    /// sichtbar markierte Zeile der Liste in Status und Fertig (setzt die ListenAnsicht), nil = keine
    public var markiertID: UUID?
    /// Film fuer Ablage > "Aus der Liste nehmen" (Cmd-Backspace): der markierte, nur wo eine Markierung zu sehen ist
    public var zuEntfernen: Eintrag? {
        guard problemBlattEintrag == nil, entfernenFrageEintrag == nil, !abbrechenFrage else { return nil }
        let e: Eintrag?
        switch zustand {
        case .auswahl, .analysiere: e = gewaehlt
        case .kodiere, .fertig: e = liste.first { $0.id == markiertID }
        default: e = nil
        }
        return e?.wirdEntfernt == false ? e : nil
    }
    /// Gesamtanteil der Liste (im Takt berechnet, steigt nur; sinkt nur, wenn sich der Umfang der Liste aendert)
    public var listeAnteil = 0.0
    @ObservationIgnored var anteilUmfang: [String] = []   // Filme, fuer die listeAnteil gilt (samt "analysiert")
    /// Zeiten, in denen die Liste angehalten war (zaehlen nicht zur Gesamtdauer)
    public var pausenzeit = 0.0
    @ObservationIgnored var pauseSeit: Date?
    /// Gesamtdauer der Liste ohne angehaltene Zeiten
    public var listeDauer: Double { max(0, jetzt.timeIntervalSince(stapelStart) - pausenzeit - (pauseSeit.map { jetzt.timeIntervalSince($0) } ?? 0)) }
    @ObservationIgnored let zielpruefung = Zielpruefung()
    @ObservationIgnored var aktivitaet: NSObjectProtocol?
    @ObservationIgnored var uhr: Timer?
    @ObservationIgnored var takt = 0
    @ObservationIgnored var analyseLaeuft: UUID?
    @ObservationIgnored var analyseAbbruch: Abbruch?
    @ObservationIgnored var stapelAbbruch = false
    /// Durchgang nur fuer diese Filme (Fortsetzen/Von vorn ausserhalb eines Durchgangs); nil = alle
    @ObservationIgnored var nurDiese: Set<UUID>?
    /// Beenden wartet, bis nichts mehr laeuft (AppDelegate antwortet macOS dann selbst)
    @ObservationIgnored var nachStopp: [() -> Void] = []
    /// Film mit behaltenem Zwischenstand, dessen "Aus der Liste nehmen" bestaetigt werden muss
    public var entfernenFrageID: UUID?
    @ObservationIgnored var testVerworfen = false
    @ObservationIgnored var kodatVerhaeltnis: Double?   // groesstes Kodat/Video in diesem Lauf (Schaetzung fuer den naechsten)
    @ObservationIgnored var messFps: [Klasse: Double] = [:]   // zuletzt gemessenes Tempo je Klasse (4k/1080) in diesem Lauf
    @ObservationIgnored public let vtenc: String
    @ObservationIgnored let standardSchluessel = "standardOrdner"

    /// Zwischendateien der App: eigener Ordner je Programm (RefineOwl / vtvorschau) im macOS-Temp-Ordner, beim Start
    /// geleert - Laeufe des Kommandozeilen-Werkzeugs (<Temp>/RefineOwl/<stempel>-<film>) bleiben unberuehrt.
    public static var tempBasis: String { zwischenWurzel + "/" + ProcessInfo.processInfo.processName }
    /// eigener Unterordner auf dem gewaehlten Laufwerk, sonst im Temp-Ordner von macOS
    static var zwischenWurzel: String {
        // Test der App selbst: ihre Einstellungen sind die des Benutzers. Ohne diese Zeile leerte ein Teststart den gewaehlten
        // Zwischenordner - auch den einer gerade kodierenden App
        if istApp && Testschalter.wert("DATEN") != nil { return Platz.wurzel }
        return UserDefaults.standard.string(forKey: "zwischenordner").map { ($0 as NSString).appendingPathComponent("RefineOwl Temp") } ?? Platz.wurzel
    }

    public init(vtenc: String) {
        self.vtenc = vtenc
        // gemerkter Standardordner: hier NICHT nachschauen, ob es ihn gibt (eine haengende Freigabe wuerde den Start einfrieren);
        // ist er nicht erreichbar, meldet das die Zielpruefung im Hintergrund
        // "" = neben der Quelle (bis 1.3.2 merkte sich der Haken dabei den Ordner des gewaehlten Films)
        if let p = UserDefaults.standard.string(forKey: standardSchluessel) {
            zielOrdner = p.isEmpty ? nil : URL(fileURLWithPath: p, isDirectory: true); alsStandard = true
        }
        if Einzelstart.einzige {   // laeuft schon eine Kopie, gehoeren die Zwischendateien ihr
            try? FileManager.default.removeItem(atPath: AppModell.tempBasis)
        }
    }

    // --- Start: Werkzeuge pruefen ------------------------------------------------------------------------------

    public func pruefen() {
        einrichtung.nachsehen()
        if einrichtung.vollstaendig {
            zustand = .bereit
            ladeListe()
        } else {
            zustand = .fehlt
        }
    }

    public func installieren() {
        zustand = .installiere
        einrichtung.installieren { [weak self] gelungen in
            if gelungen { self?.pruefen() } else { self?.zustand = .fehlt }
            self?.stoppGeprueft()   // Beenden waehrend der Installation: jetzt darf die App zugehen
        }
    }

    // --- Liste auf der Platte ----------------------------------------------------------------------------------

    func speichern() { GespeicherteListe.sichern(liste, zielOrdner: zielOrdner?.path) }

    func ladeListe() {
        guard liste.isEmpty, let d = GespeicherteListe.laden() else { return }
        if let z = d.zielOrdner { zielOrdner = URL(fileURLWithPath: z, isDirectory: true) }
        liste = d.eintraege.map { $0.eintrag() }
        auswahlID = liste.first { !$0.stand.erledigt }?.id
        zustand = .auswahl
        analyseWeiter()
    }

    // --- Bequeme Sicht auf einen Eintrag (Einzelfilm-Ansichten) -----------------------------------------------

    /// in der Auswahl angeklickter Eintrag (Standard: der erste)
    public var gewaehlt: Eintrag? { liste.first { $0.id == auswahlID } ?? liste.first }
    /// laufender Hardware-Eintrag, sonst der gerade bearbeitete, sonst der gewaehlte
    public var aktuell: Eintrag? {
        liste.first { $0.stand == .kodieren } ?? liste.first { $0.stand.laeuft } ?? gewaehlt
    }
    public var nebenher: Eintrag? {
        let hw = liste.first { $0.stand == .kodieren }
        return liste.first { ($0.stand == .einlesen || $0.stand == .abschluss) && $0.id != hw?.id && hw != nil }
    }
    public var info: FilmInfo? { gewaehlt?.info }
    public var vorschau: NSImage? { gewaehlt?.vorschau }
    public var quelle: URL? { gewaehlt?.quelle }
    public var staerke: Double { gewaehlt?.staerke ?? 0.55 }
    public var lauf: Laufstatus { aktuell?.lauf ?? Laufstatus() }
    public var istListe: Bool { liste.count > 1 }

    // --- Tempo-Liste: neuer Chip ----------------------------------------------------------------------------------

    func chipFrageStellen() {
        guard let m = TempoListe.meldbar(), UserDefaults.standard.string(forKey: "chipGefragt") != m.chip else { return }
        UserDefaults.standard.set(m.chip, forKey: "chipGefragt")
        chipFrage = m
    }
    /// Browser mit dem ausgefuellten GitHub-Issue oeffnen; abgeschickt wird erst dort
    public func chipMelden(_ m: TempoMessung) { NSWorkspace.shared.open(TempoListe.meldeAdresse(m)) }

    // --- Ende eines Laufs ------------------------------------------------------------------------------------

    func ende() {
        // eigener Ordner auf einem gewaehlten Laufwerk: leer nicht liegen lassen (rmdir nimmt nur leere Ordner)
        if werte.zwischenordner != nil {
            let b = AppModell.tempBasis
            DispatchQueue.global().async { if rmdir(b) == 0 { rmdir((b as NSString).deletingLastPathComponent) } }
        }
        schlafErlauben()
        uhr?.invalidate(); uhr = nil
        if AppModell.istApp { NSApp?.dockTile.badgeLabel = nil }
    }

    func fehler(_ text: String) {
        ende()
        fehlerText = text
        zustand = .fehler
    }

    /// Fehlertext fuer die App in der Sprache des Systems: Meldungen zur Lage (Format, Platz, Ziel, Ton ...) uebersetzt;
    /// interne Pruefungen als "Kodieren fehlgeschlagen" mit dem deutschen Protokolltext darunter
    static func fehlerTextAus(_ e: Error) -> String {
        if let f = e as? VTFehler {
            if let a = f.anzeige { return String(localized: a) }
            return String(localized: "Kodieren fehlgeschlagen – Details im Protokoll") + "\n" + f.text
        }
        return e.localizedDescription
    }

    /// Mitteilungen gibt es nur in der echten App (ohne App-Paket stuerzt UNUserNotificationCenter ab)
    static var istApp: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    func mitteilung(titel: String, text: String) {
        guard AppModell.istApp else { return }
        let c = UNMutableNotificationContent()
        c.title = titel; c.body = text; c.sound = .default
        Mitteilungen.log.notice("Mitteilung: \(titel, privacy: .public)")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    public var ergebnisZiel: URL? { (liste.count == 1 ? liste.first : liste.last { $0.stand == .fertig })?.ergebnisZiel }
    public var protokollPfad: String? { fehlerProtokoll ?? gewaehlt?.protokollPfad }

    public func ordnerOeffnen() {
        let ziele = liste.compactMap { $0.ergebnisZiel }
        if !ziele.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(Array(ziele.suffix(30))) }
    }

    public func protokollZeigen(_ e: Eintrag? = nil) {
        if let p = e?.protokollPfad ?? protokollPfad { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p, isDirectory: false)]) }
    }

    /// Fertig-Ansicht "Schliessen": fertige Filme aus der Liste; Filme mit Problem (auch fertige Dateien in "nicht verschoben")
    /// und wartende bleiben - dann zur Liste mit ihnen (bis 1.3.2 leerte "Schliessen" alles, Zwischenstaende blieben verwaist)
    public func schliessen() {
        liste.removeAll { $0.stand == .fertig }
        auswahlID = liste.first { $0.stand.istProblem }?.id ?? liste.first?.id
        zustand = liste.isEmpty ? .bereit : .auswahl
        pruefeZiele(); speichern()
    }

    /// Fehler-Ansicht "Zurueck"
    public func zurueck() {
        for e in liste where e.stand.istProblem {
            if e.info != nil && e.analyse != nil { e.stand = .bereit } else { liste.removeAll { $0.id == e.id } }
        }
        fehlerProtokoll = nil
        zustand = liste.isEmpty ? .bereit : .auswahl
        pruefeZiele(); speichern()
    }

    /// einfach formuliert; der MacBook-Zusatz nur auf MacBooks
    public static var wachText: String {
        Geraet.istLaptop ? String(localized: "Der Mac bleibt wach, bis der Film fertig ist. MacBook bitte nicht zuklappen.")
            : String(localized: "Der Mac bleibt wach, bis der Film fertig ist.")
    }
    public static var wachTextListe: String {
        Geraet.istLaptop ? String(localized: "Der Mac bleibt wach, bis die Liste fertig ist. MacBook bitte nicht zuklappen.")
            : String(localized: "Der Mac bleibt wach, bis die Liste fertig ist.")
    }

    static func stempel() -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }   // Dateinamen: immer westliche Ziffern + gregorianisch, egal welche Sprache/Region
}
