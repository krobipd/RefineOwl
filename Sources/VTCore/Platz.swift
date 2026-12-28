// Platz auf dem Zwischenlaufwerk (reicht er, um neben dem laufenden Film einen zweiten vorzubereiten?):
// immer mit den echten Zahlen des Augenblicks, nie mit typischen Groessen.
// Was ein Film auf der SSD belegt (gemessen am Ablauf, nicht geschaetzt):
//   Teil 1 vorbereiten: video.mov + aux.mka = hoechstens die Quelle -> Start braucht Quelle x 1,02 + Reserve
//   Teil 2 kodieren:    + Kodat (waechst; Hochrechnung aus dem Wachstum), danach video.mov weg
//   Teil 3 abschliessen: Kodat zusammenhaengen/DV/HDR10+/mkvmerge -> Spitze 2 x Kodat + 2 x Tonspuren -> braucht Kodat +
//                        Tonspuren zusaetzlich
import Foundation

public enum Platz {
    public static let reserve: Int64 = 10_000_000_000   // bleibt fuer macOS frei (Auslagerung, andere Programme)
    /// Platz fuer Video und Ton eines Films beim Einlesen (2 % Luft fuer die Huellen)
    public static func zumEinlesen(_ quellBytes: Int64) -> Int64 { Int64(Double(quellBytes) * 1.02) }
    /// darunter bricht der Waechter das Kodieren ab, bevor die SSD voll ist (Testschalter VT_TEST_BODEN_GB hebt die Grenze an,
    /// damit der Waechter mit Samples ausloest)
    public static var boden: Int64 {
        if let t = Testschalter.wert("BODEN_GB"), let gb = Double(t) { return Int64(gb * 1e9) }
        return 2_000_000_000
    }
    /// Zwischendateien im macOS-Temp-Ordner des Benutzers ($TMPDIR, /var/folders/.../T).
    /// Gleiche SSD wie der Benutzerordner. macOS raeumt dort selbst auf (dirhelper taeglich 3:35, Dateien aelter als 3 Tage).
    public static var wurzel: String {
        if Testschalter.wert("DATEN") != nil { return Ablage.daten.appendingPathComponent("zwischen", isDirectory: true).path }   // Tests
        return (NSTemporaryDirectory() as NSString).appendingPathComponent("RefineOwl")
    }

    static var filmeOrdner: String {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory() + "/Movies"
    }
    /// Fertige, gepruefte Filme, die nicht ans Ziel verschoben werden konnten: im Filme-Ordner (sichtbar, macOS loescht dort
    /// nichts).
    public static var nichtVerschoben: String {
        if Testschalter.wert("DATEN") != nil { return Ablage.daten.appendingPathComponent("nicht verschoben", isDirectory: true).path }   // Tests
        return (filmeOrdner as NSString).appendingPathComponent("RefineOwl")
    }

    /// Freie Bytes auf dem Laufwerk von `pfad` (muss vorhanden sein), nil = macOS gibt keine Auskunft. Nur statfs: statvfs zaehlt
    /// die Bloecke unter macOS mit 32 Bit und laeuft bei grossen Laufwerken ueber (NAS mit 1-KB-Bloecken: je 4,4 TB; 22.12.:
    /// "8,9 GB frei" statt 35 TB).
    static func freiLautMacOS(_ pfad: String) -> Int64? {
        var s = statfs()
        guard statfs(pfad, &s) == 0 else { return nil }
        let (b, ueberlauf) = s.f_bavail.multipliedReportingOverflow(by: UInt64(s.f_bsize))
        return ueberlauf ? Int64.max : Int64(clamping: b)
    }

    /// freie Bytes fuer pfad. Testschalter VT_TEST_PLATZ_GB=n: so tun, als haette das Laufwerk nur n GB fuer
    /// die Zwischendateien (frei = n GB - dort Belegtes).
    public static func frei(_ pfad: String) -> Int64 {
        // Ordner gibt es evtl. noch nicht (wird erst beim ersten Lauf angelegt): naechsten vorhandenen Elternordner fragen
        var p = pfad
        while !FileManager.default.fileExists(atPath: p) && p != "/" && !p.isEmpty { p = (p as NSString).deletingLastPathComponent }
        let echt = freiLautMacOS(p) ?? 0
        if let t = Testschalter.wert("PLATZ_GB"), let gb = Double(t) {
            return min(echt, max(0, Int64(gb * 1e9) - belegt(wurzel)))
        }
        return echt
    }

    /// Summe der Dateigroessen unter ordner (rekursiv)
    public static func belegt(_ ordner: String) -> Int64 {
        guard let e = FileManager.default.enumerator(atPath: ordner) else { return 0 }
        var s: Int64 = 0
        while let n = e.nextObject() as? String {
            if let g = (try? FileManager.default.attributesOfItem(atPath: (ordner as NSString).appendingPathComponent(n)))?[.size] as? NSNumber {
                s += g.int64Value
            }
        }
        return s
    }

    public static func groesse(_ datei: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: datei))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// "122 GB", unter 10 GB mit einer Stelle ("9,8 GB") - sonst liest sich "10 GB frei, gebraucht ~10 GB" sinnlos
    public static func gb(_ b: Int64) -> String {
        let g = Double(b) / 1e9
        return (g < 10 ? String(format: "%.1f GB", g) : String(format: "%.0f GB", g)).replacingOccurrences(of: ".", with: ",")
    }

    /// Dateiname, der sicher auf jedes Laufwerk passt (hoechstens 255 Bytes - die strengste Grenze, Linux-Speicher im Netz): der Namensteil wird an einer Zeichengrenze gekuerzt, Zusatz
    /// und Endung bleiben. Bis 1.4.4 scheiterte ein sehr langer Name erst beim Verschieben, nach dem ganzen Kodieren.
    public static func passenderName(_ basis: String, _ ende: String, bytes: Int = 255) -> String {
        var b = basis
        while !b.isEmpty && b.precomposedStringWithCanonicalMapping.utf8.count + ende.utf8.count > bytes { b.removeLast() }
        return b + ende
    }

    /// freier Dateiname in ordner (name, sonst "name (2)", ...) - eine aufgehobene Datei nie ueberschreiben
    /// Naechster freier Name wie im Finder bei "Beide behalten": "Name.mkv" -> "Name 2.mkv", "Name 3.mkv" ...
    /// Fragt den Ordner ab - auf Quelle/Ziel nur ueber warteAuf aufrufen.
    public static func freierName(_ ordner: String, _ name: String) -> String {
        let basis = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var p = (ordner as NSString).appendingPathComponent(name), n = 2
        while FileManager.default.fileExists(atPath: p) {
            p = (ordner as NSString).appendingPathComponent(passenderName(basis, " \(n).\(ext)")); n += 1
        }
        return p
    }
}

/// Erstes Paket einer Spur: Zeitpunkt in Sekunden und Dauer eines Zeittakts der Quelle (Vergleich auf einen halben Takt genau)
struct ErstesPaket {
    let sekunden: Double
    let takt: Double
    var text: String { String(format: "%.6f", sekunden) }
}

/// Zwischenstand eines Laufs zwischen den drei Teilen vorbereiten -> kodierePhase -> abschliessen.
public final class Arbeit: @unchecked Sendable {
    public let tmp: String
    public let start: Date
    var rpu: String?
    var rpuBilder = 0
    var hdr10p: String?
    var hdr10pOhnePruefung = false   // HDR10+ nur mit --skip-validation lesbar -> die Pruefung am Schluss liest genauso
    var teile: [String] = []
    var messdateien: [String] = []
    var zeiten: String?          // Zeitpunkte der Bilder (nur wenn sie nicht gleichmaessig sind)
    var bilder = 0
    public internal(set) var aufgeraeumt = false
    // Zwischenstaende (Fortsetzen ab dem ersten offenen Schritt)
    public internal(set) var eingelesen = false   // video.mov + aux.mka vollstaendig, Quell-Zeitstempel gemerkt
    public internal(set) var gesichert = false    // Dolby Vision / HDR10+ gesichert
    public internal(set) var kodiert = false      // Abschnitte vollstaendig, video.mov weg
    var quellPTS: [Int: ErstesPaket] = [:]        // erstes Paket je Ton-/Untertitelspur der Quelle (beim Einlesen mitgeschrieben)
    var dvFertig = false                          // Dolby Vision erzeugt (w.rpu zeigt darauf)
    var hevc: String?                             // aktuelle HEVC-Stufe beim Einsetzen (enc.hevc -> dv.hevc -> hdr10p.hevc)
    var dvEingesetzt = false, h10Eingesetzt = false
    public internal(set) var zusammengesetzt = false   // final.mkv vollstaendig
    public internal(set) var geprueft = false
    var pauseSeit: Date?          // Stapel: wartet zwischen zwei Teilen (zaehlt nicht zur Dauer des Films)
    public internal(set) var wartezeit = 0.0
    func weiter() { if let p = pauseSeit { wartezeit += Date().timeIntervalSince(p); pauseSeit = nil } }
    /// Kopieren ans Ziel fehlgeschlagen: die fertige Datei liegt hier
    public internal(set) var lokal: String?
    init(tmp: String, start: Date) { self.tmp = tmp; self.start = start }
    func T(_ n: String) -> String { (tmp as NSString).appendingPathComponent(n) }

    /// Groessen fuer die Platzrechnung der App (echte Dateien)
    public var videoBytes: Int64 { Platz.groesse(T("video.mov")) }
    public var tonBytes: Int64 { Platz.groesse(T("aux.mka")) }
    public var belegt: Int64 { Platz.belegt(tmp) }
    /// Kodat bisher (Abschnittsdateien von vtenc)
    public var kodatBytes: Int64 {
        let n = (try? FileManager.default.contentsOfDirectory(atPath: tmp)) ?? []
        return n.filter { $0.hasPrefix("enc") && $0.hasSuffix(".mov") }.reduce(0) { $0 + Platz.groesse(T($1)) }
    }
}

/// Waechter waehrend des Kodierens: alle 5 s freien Platz pruefen. Unter Platz.boden darf die App zuerst Vorab-Eingelesenes
/// verwerfen (knapp() == true); reicht das nicht, wird das Kodieren abgebrochen (sauber, bevor die SSD voll laeuft).
final class PlatzWaechter: @unchecked Sendable {
    let pfad: String
    let abbruch: Abbruch
    let knapp: (() -> Bool)?
    private var laeuft = true
    private let lock = NSLock()
    private(set) var ausgeloest = false
    init(pfad: String, abbruch: Abbruch, knapp: (() -> Bool)?) { self.pfad = pfad; self.abbruch = abbruch; self.knapp = knapp }
    func start() {
        let t = Thread { [self] in
            while true {
                for _ in 0..<10 { usleep(500_000); lock.lock(); let l = laeuft; lock.unlock(); if !l { return } }
                // Testschalter KNAPP=1: die erste Pruefung gilt einmal als "zu wenig Platz" (Reihenfolge Vorab-Einlesen
                // vor Kodieren pruefen, ohne die SSD wirklich zu fuellen)
                if Platz.frei(pfad) < Platz.boden || Testschalter.einmal("KNAPP") {
                    // zuerst Verzichtbares opfern (Vorab-Einlesen); ob das reicht, zeigt die naechste Runde - erst wenn nichts mehr
                    // zu opfern ist und der Platz weiter fehlt, wird das Kodieren abgebrochen
                    if let k = knapp, k() { continue }
                    lock.lock(); ausgeloest = true; lock.unlock()
                    abbruch.abbrechen()
                    return
                }
            }
        }
        t.start()
    }
    func stop() { lock.lock(); laeuft = false; lock.unlock() }
}
