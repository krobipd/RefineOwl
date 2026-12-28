// Grundlagen fuer VTCore: Ablageorte, Schritte und Ereignisse, Protokoll, JSON-Helfer, Rundung wie Python.
import Foundation
import Synchronization
import os

/// Ein Wert, den mehrere Faeden lesen und aendern
public final class Geschuetzt<T: Sendable>: Sendable {
    private let m: Mutex<T>
    public init(_ wert: T) { m = Mutex(wert) }
    public var wert: T { m.withLock { $0 } }
    @discardableResult public func aendern<R: Sendable>(_ f: (inout T) throws -> R) rethrows -> R { try m.withLock { try f(&$0) } }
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
public enum Ereignis: Sendable {
    case schritt(Schritt)                             // neuer Schritt beginnt
    case fortschritt(Schritt, Double)                 // Fortschritt im laufenden Schritt (0...1)
    case kodieren(bilder: Int, gesamt: Int, fps: Double)
    case abschnitte(Int, AbschnittHerkunft)           // gewaehlte Abschnittszahl + Herkunft
    /// Analyse: Teil, Stelle x von y innerhalb des Teils (0/0 ohne Zaehler), erledigte von allen Teilschritten
    case analyse(AnalyseTeil, stelle: Int, von: Int, erledigt: Int, gesamt: Int)
}

/// Protokoll eines Films. Zeilen kommen aus mehreren Faeden (Sperre).
public final class Protokoll: Sendable {
    private let lock = NSLock()
    public let pfad: String?
    private let aufZeile: (@Sendable (String) -> Void)?
    private let aufEreignis: (@Sendable (Ereignis) -> Void)?
    private let fmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm:ss"; return f }()
    /// Protokoll ohne Datei (Analyse in der App): Zeilen ins macOS-Protokoll (Konsole), damit ein Analysefehler eine Spur hat
    static let system = Logger(subsystem: "app.refineowl", category: "Analyse")

    public init(pfad: String?, aufZeile: (@Sendable (String) -> Void)? = nil, aufEreignis: (@Sendable (Ereignis) -> Void)? = nil) {
        self.pfad = pfad; self.aufZeile = aufZeile; self.aufEreignis = aufEreignis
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
public struct Bruch: Sendable {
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
