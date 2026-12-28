// Zustand der App (ein Fenster, das umschaltet): Werkzeugpruefung -> Quelle(n) -> Auswahl -> Status -> Fertig.
// Haekchen Balken/Dolby Vision, Entrauschen Auto/Aus/Leicht/Mittel/Stark,
// Zielordner mit "Als Standardordner merken", Statusanzeige mit aufklappbaren Details, Fertig-Meldung.
// Seit 1.1.0 eine Liste: Einstellungen einmal fuer alle, "Alle starten"; Ablauf in Stapel.swift.
import Foundation
import AppKit
import Observation
import UserNotifications
import IOKit.ps
import os
import VTCore

public enum Zustand: Equatable { case pruefe, fehlt, installiere, bereit, analysiere, auswahl, kodiere, fertig, fehler }

/// Die App laeuft je Benutzer nur einmal. macOS verhindert nur den zweiten Start derselben Datei; eine zweite Kopie (z. B. in Downloads und in
/// Programme) startete trotzdem und loeschte der ersten die Zwischendateien mitten im Kodieren (nachgestellt 22.12.).
public enum Einzelstart {
    /// true = diese Kopie hat die Sperre (gilt bis zum Prozessende, auch nach einem Absturz gibt macOS sie frei)
    public static let einzige: Bool = {
        try? FileManager.default.createDirectory(at: Ablage.daten, withIntermediateDirectories: true)
        let d = open(Ablage.daten.appendingPathComponent("laeuft-\(ProcessInfo.processInfo.processName).sperre", isDirectory: false).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return d < 0 || flock(d, LOCK_EX | LOCK_NB) == 0
    }()
    /// laeuft schon eine andere Kopie: deren Fenster nach vorn holen und diese beenden
    @MainActor public static func sicherstellen() {
        if einzige { return }
        let ich = ProcessInfo.processInfo.processIdentifier
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first { $0.processIdentifier != ich }?.activate()
        exit(0)
    }
}

/// Anzeigefertige Angaben zum Film (aus Fakten + Plan; die Vorschau baut sie direkt mit Beispielwerten).
public struct FilmInfo {
    public var dateiName: String
    public var aufloesung: String              // "4K · 3840×2160"
    public var formate: [(String, Bool)]       // (Text, HDR-Farbe)
    public var dauer: String
    public var tonText: String
    public var untertitelText: String
    public var balken: Raender
    public var quellW: Int, quellH: Int
    public var dvAnzeigen: Bool                // Haekchen nur bei HDR ohne Quell-DV
    public var dvMoeglich: Bool                // Mastering-Werte vorhanden
    public var hdr10plus: Bool
    public var rauschIndex: Double?
    public var klasse1080: Bool
    public var breitenFaktor = 1.0             // Anzeige- zu Bildpunktverhaeltnis (nicht quadratische Bildpunkte)
    /// Seitenverhaeltnis, in dem der Film gezeigt wird
    public var seiten: CGFloat { CGFloat(quellW) * breitenFaktor / CGFloat(max(quellH, 1)) }
    public init(dateiName: String, aufloesung: String, formate: [(String, Bool)], dauer: String, tonText: String, untertitelText: String,
                balken: Raender, quellW: Int, quellH: Int, dvAnzeigen: Bool, dvMoeglich: Bool, hdr10plus: Bool,
                rauschIndex: Double?, klasse1080: Bool) {
        self.dateiName = dateiName; self.aufloesung = aufloesung; self.formate = formate; self.dauer = dauer; self.tonText = tonText
        self.untertitelText = untertitelText; self.balken = balken; self.quellW = quellW; self.quellH = quellH
        self.dvAnzeigen = dvAnzeigen; self.dvMoeglich = dvMoeglich; self.hdr10plus = hdr10plus; self.rauschIndex = rauschIndex
        self.klasse1080 = klasse1080
    }
    public var hatBalken: Bool { balken.nennenswert }
}

/// Oberflaeche in einer Rechts-nach-links-Sprache (Arabisch, Hebraeisch)?
let sprachRTL = Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "de").characterDirection == .rightToLeft

/// Teile einer Anzeigezeile mit " · " verbinden. Bei Arabisch/Hebraeisch: Grundrichtung rechts-nach-links (U+200F vorn) und
/// jedes Teil eingekapselt (U+2068 … U+2069) - sonst zieht ein lateinisches Wort (NAS, Full HD) die Zahl daneben in seine
/// Leserichtung ("NAS · 70%" klebte zusammen, Unterzeile "Full HD · SDR · 44 min" lief links-nach-rechts; Bildpruefung 08.12.)
public func punktZeile(_ teile: [String]) -> String {
    guard sprachRTL else { return teile.joined(separator: " · ") }
    return "\u{200F}" + teile.map { "\u{2068}" + $0 + "\u{2069}" }.joined(separator: " · ")
}

/// Bildgroesse "3840×1600". In Arabisch/Hebraeisch als links-nach-rechts-Stueck, sonst stehen Breite und Hoehe vertauscht da
func bildmass(_ w: Int, _ h: Int) -> String { sprachRTL ? "\u{2066}\(w)×\(h)\u{2069}" : "\(w)×\(h)" }

/// Zahl mit festen Nachkommastellen in der Schreibweise des Systems (0,73 bzw. 0.73)
public func komma(_ x: Double, _ stellen: Int = 2) -> String { x.formatted(.number.precision(.fractionLength(stellen))) }

/// Zeit in der Schreibweise des Systems: unter einer Minute in Sekunden, sonst Stunden und Minuten ("12 Sek.", "44 Min.",
/// "1 Std., 5 Min." / "1 hr, 5 min"). EINE Funktion fuer Filmdauer, Restzeit und Schrittdauer - bis 1.3.2 zwei von Hand gebaute
/// ("1:05 h" bzw. "1 h 5 min") mit fuenf eigenen Texten je Sprache.
public func dauerText(_ sek: Double) -> String {
    if sek < 59.5 { return Duration.seconds(max(0, Int64(sek.rounded()))).formatted(.units(allowed: [.seconds], width: .abbreviated)) }
    return Duration.seconds(Int64((sek / 60).rounded()) * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, zeroValueUnits: .hide))
}

extension FilmInfo {
    init(_ f: Fakten, _ p: Plan, _ datei: String) {
        let klasse = Aufloesung(f.w, f.h).name
        var formate: [(String, Bool)] = []
        if f.dvProfil != 0 { formate.append(("Dolby Vision", true)) }
        if f.hdr10plus { formate.append(("HDR10+", true)) }
        if f.farbe == .pq && f.dvProfil != 5 { formate.append(("HDR10", true)) }   // Profil 5 hat kein HDR10 im Bild
        if f.farbe == .hlg { formate.append(("HLG", true)) }
        if f.farbe == .sdr { formate.append(("SDR", false)) }
        formate.append((String(localized: "\(f.bits) bit"), false))
        let ut = p.untertitel.isEmpty ? String(localized: "untertitel.keine", defaultValue: "keine", comment: "Untertitel: keine") : punktZeile(p.untertitel.map { u -> String in
            let art = u.codecID.hasPrefix("S_TEXT") || u.mp4Text ? String(localized: "untertitel.text", defaultValue: "Text", comment: "Untertitel als Text")
                : String(localized: "untertitel.bild", defaultValue: "Bild", comment: "Untertitel als Bild (PGS)")
            return u.istErzwungen ? String(localized: "\(sprachName(u.sprache)) erzwungen (\(art))") : "\(sprachName(u.sprache)) (\(art))"
        })
        self.init(dateiName: datei, aufloesung: "\(klasse) · \(bildmass(f.w, f.h))", formate: formate, dauer: dauerText(f.dauer),
                  tonText: punktZeile(p.ton.map(tonName)), untertitelText: ut, balken: f.balken, quellW: f.w, quellH: f.h,
                  dvAnzeigen: f.dvProfil == 0 && f.farbe == .pq, dvMoeglich: f.mastering != nil, hdr10plus: f.hdr10plus,
                  rauschIndex: f.rauschMittel, klasse1080: f.klasse == .hd)
        if let (a, b) = f.bildpunkt { breitenFaktor = Double(a) / Double(b) }
    }
}

/// Fortschritt eines Laufs fuer die Statusanzeige.
public struct Laufstatus {
    public var schritte: [(Schritt, String)] = []   // nur was bei diesem Film wirklich passiert
    public var schritt: Schritt?
    public var schrittAnteil = 0.0
    public var schrittStart: [Schritt: Date] = [:]
    public var schrittDauer: [Schritt: Double] = [:]
    public var bilder = 0, gesamt = 0
    public var fps = 0.0
    public var abschnitte = 0                    // gleichzeitige Abschnitte (gemessen bzw. gemerkt)
    public var tempoSekunden = 0.0               // geschaetzte Dauer der einmaligen Tempo-Messung (0 = schon gemessen)
    public var start = Date()
    public var jetzt = Date()
    public var fertig = false                    // Film fertig: alle Schritte abgehakt (auch der letzte)
    public var restSekunden: Double?             // im Takt aus der gemessenen Erfahrung berechnet (AppModell.filmRest)
    public var anteil = 0.0                      // Gesamtanteil des Films, steigt nur
    public var abschlussStart: Date?             // Beginn von Teil 3 (Nacharbeit zaehlt herunter)
    public var wartezeit = 0.0                   // Zeit zwischen den Teilen (wartet auf Hardware/Abschluss/Fortsetzen) - zaehlt nicht
    public var pauseSeit: Date?
    public var wartetAufTeil = false             // Teil fertig, naechster Teil noch nicht begonnen (vorbereitet/kodiert): Schritt abgehakt, naechster "wartet"
    public var schaetzFps = 40.0                 // gemessene Erfahrungswerte: 4K ~40, 1080p ~130 Bilder/s
    public var staerkeText = ""
    public var bildText = ""
    public var dvText = ""
    public var zielText = ""
    public init() {}

    /// Dauer des laufenden Schritts festhalten
    mutating func schrittStoppen() { if let s = schritt, let t = schrittStart[s] { schrittDauer[s] = Date().timeIntervalSince(t) } }
    /// kodierter Anteil des Films
    var kodierAnteil: Double { gesamt > 0 ? Double(bilder) / Double(gesamt) : 0 }
    /// genug kodiert, um aus dem Kodat bisher auf die Endgroesse zu schliessen (und neben dem Kodieren schon den naechsten einzulesen)
    var kodierAnteilTraegt: Bool { kodierAnteil >= 0.03 }

    /// Restzeit in Sekunden - EIN Rechenweg: AppModell.filmRest (aus der gemessenen Erfahrung), gesetzt im Takt und sofort beim
    /// Start eines Films. Bis 1.3.2 gab es hier eine zweite Rechnung, die in der ersten Sekunde jedes Films einen Ersatzwert zeigte.
    public var verbleibend: Double { restSekunden ?? 0 }
    /// Arbeitszeit: ohne die Zeit zwischen den Teilen (wie die Dauer am Ende; bis 1.2.1 zaehlte das Warten mit)
    public var vergangen: Double { max(0, jetzt.timeIntervalSince(start) - wartezeit - (pauseSeit.map { max(0, jetzt.timeIntervalSince($0)) } ?? 0)) }
    public var gesamtAnteil: Double {
        if fertig { return 1 }
        if anteil > 0 { return anteil }
        let v = vergangen, r = verbleibend
        return v + r > 0 ? min(1, v / (v + r)) : 0
    }
    public var fertigUm: Date { jetzt.addingTimeInterval(verbleibend) }
}

/// MacBook (mit eingebautem Akku)? - fuer den Hinweis in der Statusanzeige. vtvorschau kann es erzwingen.
public enum Geraet {
    nonisolated(unsafe) public static var laptopErzwingen: Bool?
    public static var istLaptop: Bool {
        if let e = laptopErzwingen { return e }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let liste = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return liste.contains { q in
            ((IOPSGetPowerSourceDescription(info, q)?.takeUnretainedValue() as? [String: Any])?[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType
        }
    }
}

/// Schrittliste fuer genau diesen Film
func schrittListe(_ f: Fakten, _ p: Plan, speicher: Speicher?, tempoMessen: Bool) -> [(Schritt, String)] {
    var s: [(Schritt, String)] = []
    // Speicher mit Namen, wenn die Quelle nicht auf diesem Mac liegt (bis 1.2.1: Faustregel "/nas/" oder "/Volumes/" = NAS)
    if let sp = speicher, sp.art != .intern { s.append((.einlesen, String(localized: "Film von „\(sp.name)“ einlesen"))) }
    else { s.append((.einlesen, String(localized: "Film einlesen"))) }
    let dvQuelle = f.dvProfil != 0, h10 = f.hdr10plus
    if dvQuelle || h10 {
        s.append((.sichern, dvQuelle && h10 ? String(localized: "Dolby-Vision- und HDR10+-Daten sichern")
                  : dvQuelle ? String(localized: "Dolby-Vision-Daten sichern") : String(localized: "HDR10+-Daten sichern")))
    }
    // nur beim ersten Film je Chip + macOS; laeuft direkt vor dem Kodieren (Hardware frei, nie neben einem Kodierlauf)
    if tempoMessen { s.append((.tempo, String(localized: "Tempo dieses Macs einmalig messen"))) }
    s.append((.kodieren, p.dvErzeugen != nil ? String(localized: "Entrauschen, kodieren und Helligkeit messen") : String(localized: "Entrauschen und kodieren")))
    if let d = p.dvErzeugen {
        s.append((.dvErzeugen, d == .hdr10plus ? String(localized: "Dolby Vision aus HDR10+ erzeugen") : String(localized: "Dolby Vision aus der Messung erzeugen")))
    }
    let dv = dvQuelle || p.dvErzeugen != nil
    if dv || h10 {
        s.append((.einsetzen, dv && h10 ? String(localized: "Dolby Vision und HDR10+ einsetzen")
                  : dv ? String(localized: "Dolby Vision einsetzen") : String(localized: "HDR10+ einsetzen")))
    }
    // ganze Saetze statt zusammengesetzter Woerter (Satzbau unterscheidet sich je Sprache)
    let ut = !p.untertitel.isEmpty, kap = f.kapitel > 0
    s.append((.zusammensetzen, ut && kap ? String(localized: "Ton, Untertitel und Kapitel einfügen")
              : ut ? String(localized: "Ton und Untertitel einfügen") : kap ? String(localized: "Ton und Kapitel einfügen")
              : String(localized: "Ton einfügen")))
    s.append((.pruefen, String(localized: "Ergebnis prüfen")))
    s.append((.verschieben, String(localized: "In den Zielordner verschieben")))
    return s
}


// --- Liste --------------------------------------------------------------------------------------------------------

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

@MainActor @Observable
public final class AppModell {
    public var zustand: Zustand = .pruefe
    public var werkzeuge: [WerkzeugStatus] = []
    public var brewFehlt = false
    public var installZeilen: [String] = []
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
    /// Ablage > "Aus der Liste nehmen" (Cmd-Backspace) fuer den gewaehlten Film
    public var kannGewaehltenEntfernen: Bool {
        guard [.auswahl, .analysiere].contains(zustand), let e = gewaehlt else { return false }   // nur wo eine Auswahl zu sehen ist
        return e.stand == .analyse || e.stand == .bereit || e.stand.erledigt
    }
    /// Gesamtanteil der Liste (im Takt berechnet, steigt nur; sinkt nur, wenn sich der Umfang der Liste aendert)
    public var listeAnteil = 0.0
    @ObservationIgnored var anteilUmfang: [String] = []   // Filme, fuer die listeAnteil gilt (samt "analysiert")
    /// Zeiten, in denen die Liste angehalten war (zaehlen nicht zur Gesamtdauer)
    public var pausenzeit = 0.0
    @ObservationIgnored var pauseSeit: Date?
    /// Gesamtdauer der Liste ohne angehaltene Zeiten
    public var listeDauer: Double { max(0, jetzt.timeIntervalSince(stapelStart) - pausenzeit - (pauseSeit.map { jetzt.timeIntervalSince($0) } ?? 0)) }
    // Zielpruefung im Hintergrund (nie im Hauptfaden - ein haengender Speicher wuerde das Fenster einfrieren)
    @ObservationIgnored var zielOrdnerProblem: [String: ZielProblem] = [:]
    @ObservationIgnored var zielOrdnerSpeicher: [String: Speicher] = [:]
    @ObservationIgnored var zielDateiDa: Set<String> = []
    @ObservationIgnored var zielPruefungLaeuft: Set<String> = []    // Zielordner, deren Pruefung gerade laeuft
    @ObservationIgnored var zielPruefungNochmal: Set<String> = []   // waehrenddessen neu angefragt -> danach noch einmal
    @ObservationIgnored var aktivitaet: NSObjectProtocol?
    @ObservationIgnored var uhr: Timer?
    @ObservationIgnored var takt = 0
    @ObservationIgnored var analyseLaeuft: UUID?
    @ObservationIgnored var analyseAbbruch: Abbruch?
    @ObservationIgnored var stapelAbbruch = false
    /// Durchgang nur fuer diese Filme (Fortsetzen/Von vorn ausserhalb eines Durchgangs); nil = alle
    @ObservationIgnored var nurDiese: Set<UUID>?
    /// Zielordner, die seit dem Start eines Durchgangs frisch geprueft wurden
    @ObservationIgnored var frischGeprueft: Set<String> = []
    /// Beenden wartet, bis nichts mehr laeuft (AppDelegate antwortet macOS dann selbst)
    @ObservationIgnored var nachStopp: [() -> Void] = []
    @ObservationIgnored var installAbbruch: Abbruch?
    @ObservationIgnored var installAufgabe: Task<Void, Never>?
    /// letzte Installation gescheitert: Meldung und die letzten Zeilen von Homebrew
    public var installFehler: String?
    public var installDetails: String?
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
        werkzeuge = pruefeWerkzeuge()
        brewFehlt = findeBrew() == nil
        if werkzeuge.allSatisfy({ $0.vorhanden }) {
            zustand = .bereit
            ladeListe()
        } else {
            zustand = .fehlt
        }
    }

    public func installieren() {
        zustand = .installiere
        installZeilen = []; installFehler = nil; installDetails = nil
        let ab = Abbruch(), brewFehlt = brewFehlt
        installAbbruch = ab
        installAufgabe = Task { @MainActor [weak self] in
            do {
                try await Installation.ausfuehren(brewFehlt: brewFehlt, abbruch: ab) { zeile in
                    Task { @MainActor in
                        self?.installZeilen.append(zeile); if (self?.installZeilen.count ?? 0) > 200 { self?.installZeilen.removeFirst() }
                        self?.werkzeuge = pruefeWerkzeuge(); self?.brewFehlt = findeBrew() == nil   // Liste zeigt gleich, was schon da ist
                    }
                }
                self?.pruefen()
            } catch {
                // neu nachsehen: ein Teil kann schon da sein. Selbst abgebrochen ist kein Fehler.
                self?.werkzeuge = pruefeWerkzeuge(); self?.brewFehlt = findeBrew() == nil; self?.zustand = .fehlt
                if !ab.abgebrochen {
                    self?.installFehler = AppModell.fehlerTextAus(error); self?.installDetails = (error as? VTFehler)?.details
                }
            }
            self?.installAbbruch = nil; self?.installAufgabe = nil
            self?.stoppGeprueft()   // Beenden waehrend der Installation: jetzt darf die App zugehen
        }
    }

    /// "Abbrechen" waehrend der Installation: beendet Laden, Warten auf den Installer und brew
    public func installAbbrechen() { installAbbruch?.abbrechen(); installAufgabe?.cancel() }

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

    // --- Quellen ------------------------------------------------------------------------------------------------

    public func quelleWaehlen() {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = true; p.allowsMultipleSelection = true
        p.allowedContentTypes = []
        p.message = String(localized: "Filme oder Ordner wählen (MKV oder MP4 mit HEVC oder H.264)")
        if p.runModal() == .OK { hinzufuegen(p.urls) }
    }

    public var kannHinzufuegen: Bool { [.bereit, .auswahl, .fertig, .fehler, .kodiere].contains(zustand) }

    /// Dateien und Ordner aufnehmen. Ordner: alle MKV, MP4 und M4V darin (auch Unterordner) ohne Samples und ohne eigene Ergebnisse.
    /// Neue Eintraege werden natuerlich sortiert angehaengt (S01E02 vor S01E10), doppelte uebersprungen.
    public func hinzufuegen(_ urls: [URL]) {
        guard kannHinzufuegen else { return }
        // Ordner im Hintergrund durchsuchen: auf einer langsamen oder haengenden Freigabe wuerde das sonst das Fenster einfrieren
        let werte = self.werte
        Task { @MainActor [weak self] in
            let neu = (try? await imEigenenFaden { AppModell.filmeSuchen(urls, werte) }) ?? []
            self?.aufnehmen(neu)
        }
    }

    nonisolated public static func filmeSuchen(_ urls: [URL], _ werte: Einstellwerte) -> [URL] {
        var neu: [URL] = []
        for u in urls {
            var ordner: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &ordner) else { continue }
            if ordner.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                while let f = e?.nextObject() as? URL {
                    let n = f.lastPathComponent.lowercased()
                    if (try? f.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        if ["sample", "samples", "refineowl temp"].contains(n) { e?.skipDescendants() }
                        continue
                    }
                    let basis = (n as NSString).deletingPathExtension
                    if ["mkv", "mp4", "m4v"].contains((n as NSString).pathExtension), !werte.istErgebnis(n), !basis.hasSuffix("-sample"), !basis.hasSuffix(".sample") { neu.append(f) }
                }
            } else {
                neu.append(URL(fileURLWithPath: u.path, isDirectory: false))
            }
        }
        return neu.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func aufnehmen(_ neu: [URL]) {
        guard kannHinzufuegen else { return }
        if zustand == .fertig || zustand == .fehler {   // neue Liste: Fertiges weg; Probleme bleiben, bis man sie entfernt
            liste.removeAll { $0.stand == .fertig }
        }
        let da = Set(liste.map { $0.quelle.standardizedFileURL.path })
        for u in neu where !da.contains(u.standardizedFileURL.path) { liste.append(Eintrag(quelle: u)) }
        if liste.isEmpty { zustand = .bereit; return }
        if zustand != .kodiere {
            zustand = liste.count == 1 && liste[0].stand == .analyse ? .analysiere : .auswahl
            if auswahlID == nil || !liste.contains(where: { $0.id == auswahlID }) { auswahlID = liste.first?.id }
        }
        speichern()
        analyseWeiter()
    }

    public func entfernen(_ e: Eintrag) {
        guard e.stand == .analyse || e.stand == .bereit || e.stand.erledigt else { return }
        // laeuft seine Analyse: abbrechen und sofort freigeben - ein spaetes Ergebnis wird verworfen (bis 1.3.0 hielt eine
        // festhaengende Analyse die Analysen aller anderen Filme auf)
        if analyseLaeuft == e.id { analyseAbbruch?.abbrechen(); analyseLaeuft = nil }
        zwischendateienLoeschen(e)
        liste.removeAll { $0.id == e.id }
        if auswahlID == e.id { auswahlID = liste.first?.id }
        if liste.isEmpty && zustand != .kodiere { zustand = .bereit }
        if zustand == .analysiere && liste.count >= 1 && liste[0].stand != .analyse { zustand = .auswahl }
        pruefeZiele(); speichern()
        analyseWeiter()
    }

    /// Ziehen in der Liste: e vor ziel einsortieren (nur Wartende umsortieren, Laufendes bleibt)
    public func verschieben(_ id: UUID, vor ziel: UUID) {
        guard id != ziel, let i = liste.firstIndex(where: { $0.id == id }), let z = liste.firstIndex(where: { $0.id == ziel }) else { return }
        let e = liste.remove(at: i)
        liste.insert(e, at: i < z ? z - 1 : z)
        speichern()
    }

    // --- Analyse (im Hintergrund, nacheinander, eigene Abbruch-Gruppe) ------------------------------------------

    func analyseWeiter() {
        guard analyseLaeuft == nil, !messungBlockiert, let e = liste.first(where: { $0.stand == .analyse }) else { return }
        analyseLaeuft = e.id
        e.analyseText = AppModell.analyseText(.quelle, 0, 0); e.analyseAnteil = 0
        var o = Optionen()
        o.stufe = .auto   // Rauschen immer messen, damit "Auto" sofort einen Wert zeigt
        o.tempBasis = AppModell.tempBasis
        let prot = Protokoll(pfad: nil)
        // Fortschritt ueber den Meldeweg des Ablaufs (bis 1.3.0 las die App dafuer deutsche Protokollzeilen aus)
        // weak schon hier: erst im Task hielte Eintrag -> Kodierer -> Protokoll -> Eintrag den Film bis zum Beenden im Speicher
        prot.aufEreignis = { [weak e] ev in
            guard case .analyse(let teil, let stelle, let von, let erledigt, let gesamt) = ev else { return }
            Task { @MainActor in
                e?.analyseText = AppModell.analyseText(teil, stelle, von)
                e?.analyseAnteil = gesamt > 0 ? min(1, Double(erledigt) / Double(gesamt)) : 0
            }
        }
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

    // --- Einstellungen fuer die ganze Liste -> Plan je Eintrag ----------------------------------------------


    public func planeAlle() {
        for e in liste where e.stand == .bereit { planen(e) }
        pruefeZiele()
    }

    /// Optionen -> Plan (ohne neue Messung); aktualisiert Anzeige
    func planen(_ e: Eintrag) {
        guard let k = e.analyse, let f = k.fakten else { return }
        var o = k.optionen
        let p = einstellung(Aufloesung(f.w, f.h))
        o.stufe = p.stufe; o.eigeneStaerke = p.eigeneStaerke; o.qualitaet = Double(p.qualitaet) / 100
        o.zuschnitt = p.balkenWeg; o.dv = p.dvHinzu; o.dvAus = !p.dvHinzu; o.tonWahl = p.ton; o.untertitelWahl = p.untertitel
        o.sprachen = werte.sprachen; o.sonstStandard = werte.sonstStandard; o.zusatz = werte.zusatz
        o.zielErsetzen = e.zielErsetzen
        o.segmenteAuto = true
        o.tempBasis = AppModell.tempBasis
        let z = zielDatei(e)
        o.ziel = z.path
        k.optionen = o
        do {
            let p = try k.planen(f, o)
            k.setzePlan(p)
            e.stufe = o.stufe
            e.info = FilmInfo(f, p, e.name)
            e.staerke = p.staerke; e.zielGroesse = (p.zielW, p.zielH); e.dvPlan = p.dvErzeugen; e.zielDatei = z
            e.schaetzBilder = Int(f.dauer * (Bruch.wert(f.fps) ?? 24)); e.klasse = f.klasse
        } catch {
            var f = VTFehler.aus(error); f.schritt = .analyse
            e.stand = .problem(Problem.aus(f, erhalten: .nichts, speicher: e.quelleSpeicher?.name))
        }
    }

    func zielDatei(_ e: Eintrag) -> URL {
        let ordner = zielOrdner ?? e.quelle.deletingLastPathComponent()
        // isDirectory angeben: sonst fragt Foundation den Speicher (lstat) - auf einer haengenden Freigabe blockiert das das
        // Fenster (gemessen 11.12. mit eingefrorenem SMB-Testserver: "Alle starten" stand, bis der Server wieder antwortete)
        return ordner.appendingPathComponent(e.zielName ?? Platz.passenderName(e.quelle.deletingPathExtension().lastPathComponent, werte.zusatz + ".mkv"), isDirectory: false)
    }

    /// Hinweise aus dem letzten Stand der Hintergrundpruefung (Datei gibt es schon -> Frage; Zielordner nicht erreichbar oder
    /// schreibgeschuetzt -> beim Start uebersprungen; FAT32 -> nur Warnung); stoesst eine neue Pruefung an. Zwei Filme mit
    /// gleichem Zielnamen brauchen keine eigene Regel: der erste wird geschrieben, beim zweiten verweigert macOS
    /// das Ueberschreiben und die App fragt (bis 1.3.1: Markierung "doppelt", beim Start uebersprungen).
    public func pruefeZiele(neuPruefen: Bool = true) {
        for e in liste where !e.stand.erledigt {
            guard let z = e.zielDatei else { e.zielHinweis = nil; e.zielWarnung = nil; continue }
            let ordner = z.deletingLastPathComponent().path
            let wartet = !e.stand.laeuft && e.stand != .kodiert && e.stand != .vorbereitet
            e.zielHinweisArt = .zielVorhanden
            if wartet && zielDateiDa.contains(z.path) && !e.zielErsetzen {
                e.zielHinweis = String(localized: "\(z.lastPathComponent) gibt es dort schon")
            } else if wartet, let zp = zielOrdnerProblem[ordner], zp == .nichtErreichbar || zp == .schreibgeschuetzt {
                let name = zielOrdnerSpeicher[ordner]?.name ?? z.deletingLastPathComponent().lastPathComponent
                e.zielHinweisArt = zp == .schreibgeschuetzt ? .zielUngeeignet : .nichtErreichbar
                e.zielHinweis = zp == .schreibgeschuetzt ? String(localized: "Zielordner auf „\(name)“ ist schreibgeschützt")
                    : String(localized: "Zielordner „\(z.deletingLastPathComponent().lastPathComponent)“ ist nicht erreichbar")
            } else {
                e.zielHinweis = nil
            }
            if let sp = zielOrdnerSpeicher[ordner] {
                e.zielSpeicher = sp
                e.zielWarnung = sp.fat32 ? String(localized: "„\(sp.name)“ ist FAT32: Dateien über 4 GB passen dort nicht") : nil
            }
        }
        if neuPruefen { zieleImHintergrundPruefen() }
    }

    /// Zielordner (erreichbar, schreibgeschuetzt, Speicher) und vorhandene Zieldateien im Hintergrund nachschauen. Gewartet
    /// wird, solange macOS wartet (keine 5-s-Grenze mehr); jeder Ordner fuer sich, sein Ergebnis gilt sofort - ein haengender
    /// Ordner haelt die Hinweise der anderen nicht auf (bis 1.3.0: alle nacheinander, Ergebnis erst am Ende).
    func zieleImHintergrundPruefen() {
        let offen = liste.filter { !$0.stand.erledigt }
        var dateienJeOrdner: [String: [String]] = [:]
        for e in offen { if let z = e.zielDatei { dateienJeOrdner[z.deletingLastPathComponent().path, default: []].append(z.path) } }
        for (o, dateien) in dateienJeOrdner {
            if zielPruefungLaeuft.contains(o) { zielPruefungNochmal.insert(o); continue }
            zielPruefungLaeuft.insert(o)
            Task { @MainActor [weak self] in
                let (problem, sp, da) = (try? await imEigenenFaden { () -> (ZielProblem?, Speicher?, Set<String>) in
                    let problem = (try? ZielProblem.pruefe(ordner: o, bytes: nil, abbruch: Abbruch())) ?? nil
                    let sp = problem == .nichtErreichbar ? nil : (warteAuf(Abbruch()) { Speicher.von(o) } ?? nil)
                    var da = Set<String>()
                    if problem != .nichtErreichbar { for d in dateien where Erreichbarkeit.pruefe(d, abbruch: Abbruch()) == .ja { da.insert(d) } }
                    return (problem, sp, da)
                }) ?? (nil, nil, [])
                guard let self = self else { return }
                self.zielOrdnerProblem[o] = problem; self.zielOrdnerSpeicher[o] = sp
                self.zielDateiDa.subtract(dateien); self.zielDateiDa.formUnion(da)
                self.zielPruefungLaeuft.remove(o)
                self.frischGeprueft.insert(o)
                self.pruefeZiele(neuPruefen: false)
                self.planeWeiter()
                if self.zielPruefungNochmal.remove(o) != nil { self.zieleImHintergrundPruefen() }
            }
        }
    }

    /// Anderer Zielordner: "Ersetzen"/"Beide behalten" galten fuer eine Datei im alten Ordner - dort nicht weiter gelten lassen,
    /// sonst wuerde eine gleichnamige Datei im neuen Ordner ohne Frage ersetzt (die Frage kommt dann neu)
    func zielEntscheidungenZuruecksetzen() {
        for e in liste where !e.stand.laeuft { e.zielErsetzen = false; e.zielName = nil; e.zielFrageAus = false }
    }

    public func zielDatei() -> URL? { gewaehlt?.zielDatei }

    public func zielWaehlen() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = String(localized: "Wählen"); p.message = String(localized: "Zielordner für die fertigen Filme")
        if p.runModal() == .OK, let u = p.url { zielGewaehlt(u) }
    }

    /// Haken gesetzt: der neu gewaehlte Ordner wird der Standard (bis 1.3.2 verschwand der Haken, der alte Standard kam beim
    /// naechsten Start zurueck)
    public func zielGewaehlt(_ u: URL) {
        zielOrdner = u
        if alsStandard { UserDefaults.standard.set(u.path, forKey: standardSchluessel) }
        planeAlle(); speichern()
    }

    /// Gemerkt wird genau, was angezeigt ist: der Zielordner oder "neben der Quelle" ("")
    public func standardSetzen(_ an: Bool) {
        alsStandard = an
        if an { UserDefaults.standard.set(zielOrdner?.path ?? "", forKey: standardSchluessel) }
        else { UserDefaults.standard.removeObject(forKey: standardSchluessel) }
    }

    /// Eintraege, die "Alle starten" wirklich kodiert
    /// (Hinweise "Zielordner nicht erreichbar/schreibgeschuetzt" sperren nicht: beim Start wird frisch geprueft; nur eine
    /// vorhandene Zieldatei braucht vorher eine Antwort)
    public var startbar: [Eintrag] { liste.filter { $0.stand == .bereit && ($0.zielHinweis == nil || $0.zielHinweisArt != .zielVorhanden) } }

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

public func stufeName(_ s: Stufe) -> String {
    switch s {
    case .auto: return String(localized: "Auto")
    case .aus: return String(localized: "Aus")
    case .leicht: return String(localized: "Leicht")
    case .mittel: return String(localized: "Mittel")
    case .stark: return String(localized: "Stark")
    case .eigene: return String(localized: "Eigene Stärke")
    }
}

/// Updates der App (Sparkle, in der App eingehaengt). Gesucht wird einmal am Tag, geladen im Hintergrund, eingespielt beim Beenden.
@MainActor @Observable
public final class Updates {
    /// Schalter in den Einstellungen; die Wahl speichert Sparkle
    public var automatisch = true { didSet { if automatisch != oldValue { schalten?(automatisch) } } }
    /// geladene Fassung, die beim Beenden eingespielt wird
    public var geladen: String?
    @ObservationIgnored public var schalten: ((Bool) -> Void)?
    @ObservationIgnored public var suchen: (() -> Void)?
    /// eine waehrend des Kodierens abgelehnte Suche nachholen
    @ObservationIgnored public var nachholen: (() -> Void)?
}

/// Mitteilungen (UserNotifications). Laut Apple zeigt macOS die Mitteilungen einer App im Vordergrund nur, wenn sie auf
/// willPresent antwortet (bis 1.3.2 fehlte die Antwort). Der Vermittler muss vor dem
/// Ende des App-Starts gesetzt sein (AppDelegate); die Erlaubnis wird wie bisher beim ersten Lauf erfragt.
public final class Mitteilungen: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let shared = Mitteilungen()
    static let log = Logger(subsystem: "app.refineowl", category: "Mitteilungen")
    public static func vermittlerSetzen() { UNUserNotificationCenter.current().delegate = shared }
    static func anmelden() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { erlaubt, fehler in
            UNUserNotificationCenter.current().getNotificationSettings { s in
                Mitteilungen.log.notice("Mitteilungen erlaubt: \(erlaubt, privacy: .public), Status \(s.authorizationStatus.rawValue, privacy: .public), Banner \(s.alertSetting.rawValue, privacy: .public), Fehler: \(fehler.map { "\($0)" } ?? "-", privacy: .public)")
            }
        }
    }
    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                       withCompletionHandler fertig: @escaping (UNNotificationPresentationOptions) -> Void) {
        Mitteilungen.log.notice("willPresent: anzeigen mit Ton - \(notification.request.content.title, privacy: .public)")
        fertig([.banner, .list, .sound])
    }
}
