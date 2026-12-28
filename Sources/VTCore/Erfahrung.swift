// Gemessene Erfahrungswerte fuer Restzeit und "fertig gegen".
// Grundlage (6 Laeufe): Bilder/s schwankten je nach Bildgroesse nach dem Zuschnitt von
// 37,6 bis 49,7, der Durchsatz in Bildpunkten pro Sekunde nur um +-4 % (285-305 Mio./s). Nacharbeit (DV erzeugen bis Pruefen)
// 12-17 s je GB Ergebnis; Einlesen/Verschieben haengen vom Speicher ab (NAS, USB-Stick ...). Gemerkt je Mac (Chip + macOS),
// jeder neue Messwert zaehlt zur Haelfte (glaettet Ausreisser). Testschalter VT_TEST_DATEN=<ordner>: eigener Ablageort, damit
// Testlaeufe die gemerkten Werte nicht veraendern.
import Foundation

public struct Erfahrung: Codable, Sendable {
    public var durchsatz: [String: Double] = [:]   // "<klasse>|filter" bzw. "<klasse>|ohne" -> Mio. Bildpunkte je Sekunde
    public var einlesen: [String: Double] = [:]    // Speicher-Kennung -> Bytes je Sekunde
    public var schreiben: [String: Double] = [:]   // Speicher-Kennung -> Bytes je Sekunde (Verschieben)
    public var nacharbeit: Double?                 // Sekunden je GB Ergebnis (DV erzeugen, Einsetzen, Zusammensetzen, Pruefen)
    public init() {}

    public static func durchsatzSchluessel(klasse: Klasse, filter: Bool) -> String { "\(klasse.rawValue)|\(filter ? "filter" : "ohne")" }
}

/// Werte je Mac (Schluessel "<Chip>|<macOS-Hauptversion>") in einer JSON-Datei der Ablage - EINE Umsetzung fuer Tempo und
/// Erfahrung (bis 1.3.2 zweimal, das Tempo ohne Zwischenspeicher und ohne atomares Schreiben). Die Oberflaeche fragt mehrmals je
/// Sekunde, deshalb ein Zwischenspeicher; Schreiben ersetzt die Datei atomar.
final class MacWerte<T: Codable & Sendable>: Sendable {
    let name: String
    private let zwischen = Geschuetzt<[String: T]?>(nil)
    init(_ name: String) { self.name = name }
    var datei: URL { Ablage.daten.appendingPathComponent(name, isDirectory: false) }
    var schluessel: String { "\(Tempospeicher.chip)|\(macOSHauptversion())" }
    private func alle(_ zwischen: inout [String: T]?) -> [String: T] {
        if let z = zwischen { return z }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let a = (try? Data(contentsOf: datei)).flatMap { try? dec.decode([String: T].self, from: $0) } ?? [:]
        zwischen = a
        return a
    }
    func lesen() -> T? { zwischen.aendern { alle(&$0)[schluessel] } }
    func aendern(_ f: (inout T?) -> Void) throws {
        try zwischen.aendern { z in
            var a = alle(&z), w = a[schluessel]
            f(&w)
            a[schluessel] = w
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
            try enc.encode(a).write(to: datei, options: .atomic)
            z = a
        }
    }
}

public enum Erfahrungsspeicher {
    static let werte = MacWerte<Erfahrung>("erfahrung.json")

    /// Erfahrung dieses Macs (leer, wenn noch nichts gemessen)
    public static func lesen() -> Erfahrung { werte.lesen() ?? Erfahrung() }

    /// Messwert einarbeiten (halb alt, halb neu) und speichern
    public static func merken(_ aendern: (inout Erfahrung) -> Void) {
        try? werte.aendern { w in var e = w ?? Erfahrung(); aendern(&e); w = e }
    }

    /// geglaettet: neuer Wert zaehlt zur Haelfte
    public static func glaetten(_ alt: Double?, _ neu: Double) -> Double { alt.map { ($0 + neu) / 2 } ?? neu }
}
