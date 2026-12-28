// Der Ablauf eines Films: Zustand, Schritte, Fehler. Die Teile selbst: AblaufAnalyse, AblaufVorbereiten, AblaufKodieren, AblaufAbschluss.
import Foundation

/// Der Ablauf eines Films: analysieren -> vorbereiten -> kodierePhase -> abschliessen (je ein eigener Teil, siehe Ablauf*.swift).
/// Die Teile laufen nacheinander, jeder in einem Faden; die App aendert Optionen, Plan und Empfaenger nur, wenn gerade keiner laeuft.
/// Darauf beruht `@unchecked Sendable` - der Compiler kann diese Reihenfolge nicht sehen.
public final class Kodierer: @unchecked Sendable {
    public private(set) var quelle: String
    public var optionen: Optionen
    public let protokoll: Protokoll
    public let vtenc: String
    public let version: String
    public internal(set) var fakten: Fakten?
    public internal(set) var plan: Plan?
    let stamp: String
    let base: String

    public init(quelle: String, optionen: Optionen, protokoll: Protokoll, vtenc: String, version: String, stamp: String) {
        self.quelle = (quelle as NSString).standardizingPath.hasPrefix("/") ? (quelle as NSString).standardizingPath
            : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(quelle)
        self.optionen = optionen; self.protokoll = protokoll; self.vtenc = vtenc; self.version = version; self.stamp = stamp
        self.base = ((self.quelle as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    func log(_ s: String = "") { protokoll.log(s) }

    /// erste Protokollzeile (Analyse und Lauf); Chipname einmal je Prozess (bis 1.3.2 je Film zweimal per sysctl-Programm)
    func kopfZeile() { log("RefineOwl \(version) auf \(Tempospeicher.chip), macOS \(macOSHauptversion()): \((quelle as NSString).lastPathComponent)") }

    /// Laufwerk kam unter anderem Pfad zurueck (z. B. "T7 1"): Quelle umlenken (Plan bleibt; das Ziel setzt die App neu)
    public func quelleUmlenken(_ neu: String) { log("Quelle jetzt unter: " + neu); quelle = neu }

    /// App: nach der Analyse folgt noch das Vorschaubild (zaehlt im Fortschrittsbalken mit)
    public var analyseMitVorschau = false
    /// App: nur messen, nichts entscheiden - Presets und Sprachen wendet sie danach an (und nach jeder Aenderung wieder)
    public var nurMessen = false

    public struct Ergebnis: Sendable {
        public let ziel: String; public let bytes: Int64; public let sekunden: Double
        public init(ziel: String, bytes: Int64, sekunden: Double) { self.ziel = ziel; self.bytes = bytes; self.sekunden = sekunden }
    }

    /// Schritt 1-6. Vorher analysiere() (und ggf. planen() mit geaenderten Optionen -> setzePlan).
    public func setzePlan(_ p: Plan) { plan = p }

    /// Platz fuer die Teile (Stapel): was andere laufende Filme noch brauchen werden (Bytes); CLI/Einzelfilm 0.
    public var platzVorbehalt: @Sendable () -> Int64 = { 0 }
    /// Kodieren: unter Platz.boden darf die App zuerst Vorab-Eingelesenes verwerfen (true = etwas wird frei gemacht). Wird aus
    /// dem Faden des Platzwaechters gerufen.
    public var platzKnapp: (@Sendable () -> Bool)?
    /// Verschieben: Name der .part-Datei merken, bevor kopiert wird (nil = keine mehr); `altePart` = gemerkte .part-Datei eines
    /// frueheren Versuchs fuer genau diesen Film - wird vor dem neuen Versuch geloescht (nach einem Absturz blieb sie bis 1.3.2 liegen)
    public var partMerken: (@Sendable (String?) -> Void)?
    public var altePart: String?

    /// Zwischenordner dieses Laufs (die App misst darin schon waehrend des Einlesens, was belegt ist)
    public var tmpPfad: String { (optionen.tempBasis as NSString).appendingPathComponent(stamp + "-" + Platz.passenderName(String(base.prefix(40)), "", bytes: 160)) }

    // --- Schritte, Fehler, Protokoll ---------------------------------------------------------------------------------

    /// zuletzt begonnener Schritt (fuer Fehlermeldung und Protokoll)
    public internal(set) var aktuellerSchritt: Schritt?
    /// zuletzt angelegter Zwischenstand - scheitert Teil 1, holt die App ihn hier ab (Fortsetzen) bzw. die CLI raeumt ihn weg
    public internal(set) var letzteArbeit: Arbeit?

    /// Schritt beginnt: Oberflaeche informieren, merken; Testschalter VT_TEST_FEHLER greift hier
    func schritt(_ s: Schritt) throws {
        aktuellerSchritt = s
        protokoll.melde(.schritt(s))
        try Testschalter.pruefe(s)
    }

    /// Fehler eines Teils: Schritt ergaenzen und EINMAL ins Protokoll schreiben, mit den letzten Meldungen des Programms
    /// (bis 1.2.1 stand ein Fehler der App nie im Protokoll - "Details im Protokoll" zeigte ins Leere)
    func protokolliere(_ e: Error) -> VTFehler {
        var f = VTFehler.aus(e)
        if f.schritt == nil { f.schritt = aktuellerSchritt }
        // Programm scheitert, weil die Platte der Zwischendateien voll ist (Meldung von macOS oder echter freier Platz unter dem
        // Boden): "Zu wenig Platz auf dem Mac" statt "… ist abgebrochen" (bis 1.3.2)
        if f.art == .programm && (Speicherfehler.platzVoll(text: f.details ?? "") || Platz.frei(optionen.tempBasis) < Platz.boden) {
            f.art = .platzMac
        }
        // Laufwerk der Zwischendateien abgezogen: jedes Programm scheitert dann irgendwie - die Ursache nennen
        if f.art != .abgebrochen && f.art != .platzMac, let w = letzteArbeit, w.lokal == nil, !w.aufgeraeumt, !FileManager.default.fileExists(atPath: w.tmp) {
            f.art = .zwischenWeg
        }
        if !f.protokolliert && f.art != .abgebrochen {
            log("FEHLER" + (f.schritt.map { " (\($0.protokollName))" } ?? "") + ": " + f.text)
            if let d = f.details?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                for z in d.split(separator: "\n").suffix(20) { log("    | " + z) }
            }
            f.protokolliert = true
        }
        return f
    }

    /// Schritt 1-6 in einem Stueck (CLI). Der Stapel der App ruft die drei Teile einzeln.
    public func kodiere(start tStart: Date = Date()) throws -> Ergebnis {
        let w: Arbeit
        do { w = try vorbereiten(start: tStart) } catch { if let a = letzteArbeit { aufraeumen(a) }; throw error }
        defer { aufraeumen(w) }
        try kodierePhase(w)
        return try abschliessen(w)
    }

    /// Zwischenordner weg (oder mit --behalten melden, wo er liegt); mehrfach aufrufbar
    public func aufraeumen(_ w: Arbeit) {
        if w.aufgeraeumt { return }
        w.aufgeraeumt = true
        if !optionen.behalten { try? FileManager.default.removeItem(atPath: w.tmp) }
        else { log("Zwischendateien bleiben: " + w.tmp) }
    }
}
