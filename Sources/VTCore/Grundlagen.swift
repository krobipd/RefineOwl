// Grundlagen fuer VTCore: Fehler, Protokoll, Programmaufrufe, JSON-Helfer, Rundung wie Python.
import Foundation
import CryptoKit
import os

/// Art eines Fehlers - danach richten sich Meldung und Knoepfe der App: in jedem Schritt eine klare
/// Fehlermeldung und, wo es geht, Fortsetzen oder Neubeginn.
public enum FehlerArt: String, Codable, Sendable {
    case nichtErreichbar    // Speicher von Quelle oder Ziel weg (abgezogen, Freigabe getrennt)
    case keinZugriff        // macOS erlaubt das Lesen der Quelle nicht (Dateirechte, Datenschutz-Freigabe)
    case haengt             // Zugriff steht still (kein Fortschritt), z. B. Freigabe ohne Antwort
    case platzMac           // zu wenig Platz fuer die Zwischendateien auf dem Mac
    case zwischenWeg        // Laufwerk der Zwischendateien nicht mehr da
    case zielUngeeignet     // Ziel schreibgeschuetzt oder Datei zu gross fuer das Dateisystem (FAT32)
    case zielVoll           // auf dem Ziel ist zu wenig Platz
    case zielVorhanden      // Zieldatei gibt es schon
    case programm           // ein Werkzeug (ffmpeg, mkvmerge, dovi_tool, hdr10plus_tool, vtenc) bricht mit Fehlercode ab
    case pruefung           // die Pruefung findet eine Abweichung - das Ergebnis waere fehlerhaft
    case quelleUngeeignet   // Format, Zeilensprung, Dolby Vision Profil 5 ...
    case tonSprache         // keine Tonspur in den gewaehlten Sprachen
    case werkzeug           // ein Werkzeug fehlt
    case intern             // unerwartete Daten
    case abgebrochen        // vom Benutzer (oder beim Verwerfen) abgebrochen
}

/// Fehler: `text` (deutsch) geht ins Protokoll; `anzeige` ist der uebersetzbare Text fuer die App (Bundle der App,
/// String-Katalog). `art` bestimmt Meldung und Knoepfe, `schritt` wo es passiert ist, `programm`/`details` die letzten
/// Meldungen des Werkzeugs. `protokolliert`: die FEHLER-Zeile steht schon im Protokoll (nicht doppelt schreiben).
public struct VTFehler: Error, CustomStringConvertible {
    public let text: String
    public let anzeige: String.LocalizationValue?
    public var art: FehlerArt
    public var schritt: Schritt?
    public var programm: String?
    public var details: String?
    public var protokolliert = false
    /// Ziel ist FAT32 und die Datei zu gross (eigenes Feld - bis 1.3.2 suchte die Meldung "FAT32" im Protokolltext)
    public var fat32 = false
    public init(_ text: String, anzeige: String.LocalizationValue? = nil, art: FehlerArt = .intern, programm: String? = nil,
                details: String? = nil) {
        self.text = text; self.anzeige = anzeige; self.art = art; self.programm = programm; self.details = details
    }
    public var description: String { text }
    /// beliebiger Fehler als VTFehler (Foundation-Fehler z. B. beim Anlegen von Ordnern)
    public static func aus(_ e: Error) -> VTFehler {
        if let f = e as? VTFehler { return f }
        return VTFehler("\(e.localizedDescription)", art: .intern, details: "\(e)")
    }
}

/// Alle Testschalter an einem Ort (Umgebungsvariablen VT_TEST_<NAME>; bis 1.3.2 an jeder Stelle einzeln gelesen):
///   FEHLER=schritt[:art][,...]  der Schritt scheitert EINMAL je Prozess (Schritt-Namen wie im Enum Schritt, Art wie FehlerArt)
///   HAENGEN=einlesen|verschieben|zielpruefung  einmal einen festhaengenden Zugriff vortaeuschen (Abbrechen wartet nicht)
///   ABBRUCH_VOR_VTENC=1  Abbrechen genau vor dem Start von vtenc
///   HAENGEN_ABFRAGEN=n  n Dateiabfragen haengen bis Programmende (kein Stillstand der Liste)
///   KNAPP=1  die erste Pruefung des Platzwaechters gilt einmal als "zu wenig Platz"
///   PLATZ_GB=n / BODEN_GB=n  so tun, als gaebe es nur n GB fuer Zwischendateien / Platzwaechter-Grenze anheben
///   VERWERFEN=1  einmal Vorab-Eingelesenes verwerfen, sobald der laufende Film zur Haelfte kodiert ist
///   TONVERSATZ_MS=n  Ton im Zwischenstand verschieben (die Pruefung muss anschlagen)
///   OHNE_QUELL_DV=1  Dolby Vision der Quelle ignorieren
///   DATEN=<ordner>  alle Daten (Erfahrung, Tempo, Liste, Protokolle) dorthin statt in die echte Ablage
///   ZUSTAND=<datei>, AUTOSTART=1, EINSTELLUNGEN=1, FORTSETZEN=..  Pruefhilfe der App (ohne Bildschirm)
///   FEHLT=.., KEIN_BREW=1, NUR_PKG_PRUEFEN=1  Installationstest
public enum Testschalter {
    /// Wert eines Testschalters (nil = nicht gesetzt oder leer)
    public static func wert(_ name: String) -> String? {
        guard let w = ProcessInfo.processInfo.environment["VT_TEST_" + name], !w.isEmpty else { return nil }
        return w
    }
    /// Schalter gesetzt und in diesem Prozess noch nicht ausgeloest (danach laeuft alles normal)
    public static func einmal(_ name: String, teil: String = "") -> Bool {
        guard wert(name) != nil else { return false }
        lock.lock(); defer { lock.unlock() }
        return ausgeloest.insert(name + teil).inserted
    }
    nonisolated(unsafe) static var ausgeloest = Set<String>()
    static let lock = NSLock()
    static func pruefe(_ s: Schritt) throws {
        guard let spec = Testschalter.wert("FEHLER") else { return }
        for teil in spec.split(separator: ",") {
            let t = teil.split(separator: ":").map(String.init)
            guard t.first == "\(s)" else { continue }
            lock.lock(); let neu = ausgeloest.insert("\(s)").inserted; lock.unlock()
            guard neu else { return }
            let art = t.count > 1 ? (FehlerArt(rawValue: t[1]) ?? .programm) : .programm
            throw VTFehler("TEST: \(s) scheitert absichtlich (VT_TEST_FEHLER, \(art.rawValue))", art: art,
                           programm: art == .programm ? "testprogramm" : nil, details: art == .programm ? "Testprogramm: Fehlercode 1" : nil)
        }
    }
}

/// Ablageorte der App - von macOS erfragt (FileManager), nicht von Hand gebaut (bis 1.3.2 sechsmal "Library/..."). Mit dem
/// Testschalter DATEN liegt alles (Erfahrung, Tempo, Liste, Protokolle) im Testordner - Tests beruehren die echte Ablage nie
/// (bis 1.3.2 galt er nur fuer die Erfahrung; Tests konnten die echte Abschnittszahl ueberschreiben).
public enum Ablage {
    /// ~/Library/Application Support/RefineOwl
    public static var daten: URL {
        if let t = Testschalter.wert("DATEN") { return URL(fileURLWithPath: t, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RefineOwl", isDirectory: true)
    }
    /// ~/Library/Logs/RefineOwl (macOS-Ort fuer Protokolle)
    public static var protokolle: URL {
        if let t = Testschalter.wert("DATEN") { return URL(fileURLWithPath: t, isDirectory: true).appendingPathComponent("Logs", isDirectory: true) }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/RefineOwl", isDirectory: true)
    }
}

/// Bytes fuer Meldungen in der Sprache des Systems (z. B. "122 GB")
public func groesseText(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

/// Arbeitsschritte in Laufreihenfolge (die Statusanzeige zeigt nur, was bei diesem Film wirklich passiert)
public enum Schritt: Int, Comparable, CaseIterable, Codable, Sendable {
    case analyse = 0, einlesen, sichern, tempo, kodieren, dvErzeugen, einsetzen, zusammensetzen, pruefen, verschieben
    public static func < (a: Schritt, b: Schritt) -> Bool { a.rawValue < b.rawValue }
    /// Name im (deutschen) Protokoll
    public var protokollName: String {
        switch self {
        case .analyse: return "Analyse"
        case .einlesen: return "Einlesen"
        case .sichern: return "Dolby Vision/HDR10+ sichern"
        case .tempo: return "Tempo-Messung"
        case .kodieren: return "Entrauschen + Kodieren"
        case .dvErzeugen: return "Dolby Vision erzeugen"
        case .einsetzen: return "Einsetzen"
        case .zusammensetzen: return "Zusammensetzen"
        case .pruefen: return "Pruefen"
        case .verschieben: return "Verschieben"
        }
    }
}

/// Teile der Analyse fuer die Fortschrittsanzeige
public enum AnalyseTeil: Sendable { case quelle, balken, rauschen, vorschau }

/// Woher die Abschnittszahl stammt (bis 1.3.2 ein Text, den die Oberflaeche mit "eben gemessen" verglich)
public enum AbschnittHerkunft: Equatable, Sendable { case gemessenAm(Date), ebenGemessen, tempoListe, standard }

/// Ereignisse fuer die Oberflaeche. Die Kommandozeile nutzt nur die Protokollzeilen.
public enum Ereignis {
    case schritt(Schritt)                             // neuer Schritt beginnt
    case fortschritt(Schritt, Double)                 // Fortschritt im laufenden Schritt (0...1)
    case kodieren(bilder: Int, gesamt: Int, fps: Double)
    case abschnitte(Int, AbschnittHerkunft)           // gewaehlte Abschnittszahl + Herkunft
    /// Analyse: Teil, Stelle x von y innerhalb des Teils (0/0 ohne Zaehler), erledigte von allen Teilschritten
    case analyse(AnalyseTeil, stelle: Int, von: Int, erledigt: Int, gesamt: Int)
}

/// Speicherfehler, wie macOS sie meldet (Fehlerbehandlung wie macOS sie vorsieht, keine eigenen
/// Zeitgrenzen). EINE Tabelle fuer beides: Fehlercodes eigener Dateizugriffe und den Text, den macOS zu diesen Codes liefert
/// (strerror) - genau diesen Text geben ffmpeg und ffprobe aus. Die Texte kommen von macOS, keiner steht fest im Code.
public enum Speicherfehler {
    static let nichtErreichbar: [Int32] = [ENXIO, EIO, ENOENT, ENOTCONN, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ESTALE]
    static let antwortetNicht: [Int32] = [ETIMEDOUT]
    /// Art zu einem Fehlercode von macOS (nil = kein Speicherfehler)
    public static func art(code: Int32) -> FehlerArt? {
        if antwortetNicht.contains(code) { return .haengt }
        if nichtErreichbar.contains(code) { return .nichtErreichbar }
        return nil
    }
    /// Art zu einer Programmausgabe: enthaelt sie den macOS-Text eines dieser Codes?
    public static func art(text: String) -> FehlerArt? {
        for c in antwortetNicht + nichtErreichbar where text.contains(String(cString: strerror(c))) { return art(code: c) }
        return nil
    }
    /// Programmausgabe mit dem macOS-Text zu ENOSPC: die Platte der Zwischendateien ist voll (die Programme schreiben nur dorthin)
    public static func platzVoll(text: String) -> Bool { text.contains(String(cString: strerror(ENOSPC))) }
}

/// Auf eine Dateiabfrage warten (fileExists, Groesse, Laufwerk ...), solange macOS wartet - ohne eigene Zeitgrenze. Die Abfrage
/// laeuft in einem eigenen Faden: auf einem haengenden Speicher blockiert schon das Nachschauen (gemessen 11.12.). Abbrechen
/// beendet das Warten sofort (nil); der Faden endet, wenn macOS ihn freigibt. Ersetzt die drei frueheren Faden-Helfer.
public func warteAuf<T>(_ abbruch: Abbruch = Abbruch.aktuell, _ arbeit: @escaping () -> T) -> T? {
    let fertig = DispatchSemaphore(value: 0), lock = NSLock()
    var ergebnis: T?
    Thread { let r = arbeit(); lock.lock(); ergebnis = r; lock.unlock(); fertig.signal() }.start()
    while fertig.wait(timeout: .now() + 0.2) == .timedOut {   // 0,2 s: nur wie oft nach "Abbrechen" geschaut wird
        if abbruch.abgebrochen { return nil }
    }
    lock.lock(); defer { lock.unlock() }
    return ergebnis
}

/// Blockierende Arbeit (Programme, Dateizugriffe, Warten auf macOS) in einem eigenen Faden statt im gemeinsamen Faden-Vorrat
/// von Swift Concurrency: der hat nur so viele Faeden wie Kerne, blockierte Faeden legten sonst alle weiteren Schritte still
/// (Apple, WWDC21 "Swift concurrency: Behind the scenes"). Bis 1.3.2 lief diese Arbeit in Task.detached.
public func imEigenenFaden<T>(_ arbeit: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
        Thread { c.resume(with: Result { try arbeit() }) }.start()
    }
}

public final class Protokoll: @unchecked Sendable {
    private let lock = NSLock()
    public let pfad: String?
    public var aufZeile: ((String) -> Void)?
    public var aufEreignis: ((Ereignis) -> Void)?
    private let fmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm:ss"; return f }()
    /// Protokoll ohne Datei (Analyse in der App): Zeilen ins macOS-Protokoll (Konsole), damit ein Analysefehler eine Spur hat
    static let system = Logger(subsystem: "app.refineowl", category: "Analyse")

    public init(pfad: String?) {
        self.pfad = pfad
        if let p = pfad { FileManager.default.createFile(atPath: p, contents: nil) }
    }

    /// Je Zeile oeffnen, anhaengen, schliessen: kein offener Dateizugriff je Film (bis 1.3.2 blieb die Datei offen, solange der
    /// Film in der Liste stand). Schreibfehler (SSD voll) brechen nichts ab und stuerzen nicht ab (bis 1.3.2 FileHandle.write ohne
    /// Fehlermeldung - bei voller SSD ein Absturz); den Platz ueberwachen die Platzwaechter.
    public func log(_ msg: String = "") {
        lock.lock(); defer { lock.unlock() }
        let zeile = fmt.string(from: Date()) + " " + msg
        aufZeile?(zeile)
        guard let p = pfad else { Protokoll.system.info("\(zeile, privacy: .public)"); return }
        guard let h = FileHandle(forWritingAtPath: p) else { return }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data((zeile + "\n").utf8))
        try? h.close()
    }

    public func melde(_ e: Ereignis) { aufEreignis?(e) }
}

// --- Programmaufrufe ----------------------------------------------------------------------------------------------

public enum Werkzeuge {
    /// Suchpfad: Homebrew zuerst, dann ~/.local/bin, dann der bestehende PATH.
    public static var suchpfad: [String] = {
        let alt = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        return ["/opt/homebrew/bin", NSHomeDirectory() + "/.local/bin"] + alt
    }()

    /// Ordner von Homebrew in den Suchpfad aufnehmen (brew kann woanders liegen)
    public static func suchpfadErgaenzen(_ brew: String) {
        let dir = (brew as NSString).deletingLastPathComponent
        if !suchpfad.contains(dir) { suchpfad.insert(dir, at: 0) }
    }

    public static func finde(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        for d in suchpfad {
            let p = (d as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static func url(_ name: String) throws -> URL {
        guard let p = finde(name) else { throw VTFehler("Werkzeug fehlt: \(name)", anzeige: "Werkzeug fehlt: \(name)", art: .werkzeug, programm: name) }
        return URL(fileURLWithPath: p)
    }

    static var umgebung: [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = suchpfad.joined(separator: ":")
        return e
    }
}

extension Process {
    /// Programm mit Argumenten, Suchpfad der App und ohne Eingabe - noch nicht gestartet. Ohne "/" im Namen aus dem Suchpfad.
    static func programm(_ args: [String]) throws -> Process {
        let p = Process()
        p.executableURL = try Werkzeuge.url(args[0]); p.arguments = Array(args.dropFirst())
        p.environment = Werkzeuge.umgebung; p.standardInput = FileHandle.nullDevice
        return p
    }
}

public struct Lauf {
    public let status: Int32
    public let daten: Data
    public let fehlerDaten: Data
    public var ausgabe: String { String(decoding: daten, as: UTF8.self) }
    public var fehlerText: String { String(decoding: fehlerDaten, as: UTF8.self) }
}

func ende(_ s: String, _ n: Int) -> String { s.count > n ? String(s.suffix(n)) : s }

/// Programm starten, Ausgaben mitlesen (beide Rohre gleichzeitig, sonst haengt es bei grossen Ausgaben). Gewartet wird, solange
/// das Programm laeuft - ohne eigene Zeitgrenze (ein langsamer Speicher ist langsam, nicht kaputt). Abbrechen
/// beendet das Warten sofort, auch wenn das Programm an einem haengenden Speicher festsitzt (es endet, wenn macOS es freigibt);
/// nach Abbrechen startet kein Programm mehr. `speicher: true` bei Aufrufen auf Quelle oder Ziel: enthaelt die Fehlerausgabe einen
/// Speicherfehler von macOS (Tabelle Speicherfehler), heisst der Fehler nichtErreichbar/haengt statt Programmfehler.
@discardableResult
public func lauf(_ args: [String], pruefen: Bool = true, speicher: Bool = false) throws -> Lauf {
    let abbruch = Abbruch.aktuell
    try abbruch.pruefe()
    let p = try Process.programm(args)
    let o = Pipe(), e = Pipe()
    p.standardOutput = o; p.standardError = e
    try p.run()
    abbruch.an(p)   // "Abbrechen" beendet jedes laufende Programm, nicht nur vtenc
    defer { abbruch.ab(p) }
    let lock = NSLock()
    var od = Data(), ed = Data()
    let g = DispatchGroup()
    g.enter(); DispatchQueue.global().async { let d = (try? o.fileHandleForReading.readToEnd()) ?? Data(); lock.lock(); od = d; lock.unlock(); g.leave() }
    g.enter(); DispatchQueue.global().async { let d = (try? e.fileHandleForReading.readToEnd()) ?? Data(); lock.lock(); ed = d; lock.unlock(); g.leave() }
    while g.wait(timeout: .now() + 0.2) == .timedOut {   // 0,2 s: nur wie oft nach "Abbrechen" geschaut wird
        if abbruch.abgebrochen { throw VTFehler("abgebrochen", art: .abgebrochen) }
    }
    p.waitUntilExit()
    lock.lock(); defer { lock.unlock() }
    let r = Lauf(status: p.terminationStatus, daten: od, fehlerDaten: ed)
    // Aufruf auf Quelle/Ziel: ein Speicherfehler von macOS zaehlt auch bei Fehlercode 0 (ffmpeg endet nach Lesefehlern mit 0)
    if speicher, let art = Speicherfehler.art(text: r.fehlerText) {
        let name = (args[0] as NSString).lastPathComponent
        throw VTFehler("\(name): Quelle nicht vollstaendig lesbar", art: art, programm: name,
                       details: ende(r.fehlerText.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
    }
    if pruefen && r.status != 0 {
        try abbruch.pruefe()   // beendet durch Abbrechen -> Abbruch, kein Programmfehler
        let name = (args[0] as NSString).lastPathComponent
        throw VTFehler("\(name) fehlgeschlagen (Fehlercode \(r.status))", art: (speicher ? Speicherfehler.art(text: r.fehlerText) : nil) ?? .programm,
                       programm: name, details: ende((r.fehlerText + r.ausgabe).trimmingCharacters(in: .whitespacesAndNewlines), 1500))
    }
    return r
}

/// a | b; Fehlertexte in <logname>.a und <logname>.b. Liefert (Status a, Status b).
public func rohr(_ a: [String], _ b: [String], _ logname: String) throws -> (Int32, Int32) {
    FileManager.default.createFile(atPath: logname + ".a", contents: nil)
    FileManager.default.createFile(atPath: logname + ".b", contents: nil)
    guard let ea = FileHandle(forWritingAtPath: logname + ".a"), let eb = FileHandle(forWritingAtPath: logname + ".b") else {
        throw VTFehler("Protokolldatei \(logname) nicht anlegbar", art: .intern)
    }
    defer { try? ea.close(); try? eb.close() }
    let pa = try Process.programm(a), pb = try Process.programm(b)
    let r = Pipe()
    pa.standardOutput = r; pa.standardError = ea
    pb.standardInput = r; pb.standardOutput = eb; pb.standardError = eb
    try pa.run(); try pb.run()
    Abbruch.aktuell.an(pa); Abbruch.aktuell.an(pb)
    defer { Abbruch.aktuell.ab(pa); Abbruch.aktuell.ab(pb) }
    pb.waitUntilExit(); pa.waitUntilExit()
    return (pa.terminationStatus, pb.terminationStatus)
}

public func sha256(_ pfad: String) throws -> String {
    guard let h = FileHandle(forReadingAtPath: pfad) else { throw VTFehler("nicht lesbar: \(pfad)", art: .intern) }
    defer { try? h.close() }
    var s = SHA256()
    while let d = try h.read(upToCount: 1 << 22), !d.isEmpty { s.update(data: d) }
    return s.finalize().map { String(format: "%02x", $0) }.joined()
}

// --- JSON wie Python-Woerterbuecher ---------------------------------------------------------------------------------

public typealias JSON = [String: Any]

func jsonLesen(_ d: Data) throws -> Any { try JSONSerialization.jsonObject(with: d) }
func jsonObjekt(_ d: Data) throws -> JSON {
    guard let o = try jsonLesen(d) as? JSON else { throw VTFehler("JSON unerwartet", art: .intern) }
    return o
}

extension Dictionary where Key == String, Value == Any {
    func s(_ k: String) -> String? {
        switch self[k] {
        case let x as String: return x
        case let x as NSNumber: return x.stringValue
        default: return nil
        }
    }
    /// int(x or 0) wie in Python (Zahl oder Zahl-Text)
    func i(_ k: String) -> Int {
        switch self[k] {
        case let x as NSNumber: return x.intValue
        case let x as String: return Int(x.trimmingCharacters(in: .whitespaces)) ?? Int(Double(x) ?? 0)
        default: return 0
        }
    }
    func b(_ k: String) -> Bool {
        switch self[k] {
        case let x as NSNumber: return x.boolValue
        case let x as String: return !x.isEmpty
        default: return false
        }
    }
    func o(_ k: String) -> JSON { self[k] as? JSON ?? [:] }
    func a(_ k: String) -> [JSON] { self[k] as? [JSON] ?? [] }
}

// --- Zahlen wie Python ------------------------------------------------------------------------------------------------

/// Python round(x) (ganzzahlig, Gleichstand zur geraden Zahl)
func pyRound(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }
/// Python round(x, 2) - korrekt gerundet ueber die Dezimaldarstellung
func pyRound2(_ x: Double) -> Double { Double(String(format: "%.2f", x))! }
func f2(_ x: Double) -> String { String(format: "%.2f", x) }
func f0(_ x: Double) -> String { String(format: "%.0f", x) }
/// Python str(float): kuerzeste Darstellung (0.55 -> "0.55", 1.0 -> "1.0")
func pyStr(_ x: Double) -> String { "\(x)" }

/// Bruch aus ffprobe ("35400/50000", "1000/1", "24000/1001", "24")
public struct Bruch {
    let z: Int64, n: Int64
    init?(_ s: String) {
        let t = s.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        if t.count == 2, let a = Int64(t[0]), let b = Int64(t[1]), b != 0 { z = a; n = b }
        else if t.count == 1, let a = Int64(t[0]) { z = a; n = 1 }
        else { return nil }
    }
    var wert: Double { Double(z) / Double(n) }
    /// Wert eines Bruchs aus Text, nil = kein gueltiger Bruch (ersetzt die zweite Bruch-Hilfe der Oberflaeche, die bei "0/0" 0 lieferte)
    public static func wert(_ s: String) -> Double? { Bruch(s)?.wert }
    /// int(round(Fraction * s)) mit Gleichstand zur geraden Zahl (exakt, wie Python)
    func gerundet(mal s: Int64) -> Int64 {
        let p = z * s
        var q = p / n, r = p % n
        if r < 0 { q -= 1; r += n }
        let zweiR = 2 * r
        if zweiR > n || (zweiR == n && q % 2 != 0) { q += 1 }
        return q
    }
}
