// Begriffe des Ablaufs: Stufe, Farbe, Klasse, Optionen, Fakten ueber die Quelle, Plan fuer den Lauf.
import Foundation

/// Stufen, gemessen: 0,55 = NLMeans Light, 0,75 = etwa Strong, 1,0 = staerker
public enum Stufe: String, CaseIterable, Codable, Sendable { case auto, aus, leicht, mittel, stark, eigene }
let STUFEN: [Stufe: (Double, String)] = [.aus: (0.0, "aus = nur kodieren, --kein-entrauschen"), .leicht: (0.55, "normal = NLMeans Light"), .mittel: (0.75, "mittel = etwa HandBrake Strong"),
                                         .stark: (1.0, "stark = staerker als HandBrake"), .eigene: (0.7, "eigene Staerke")]
extension Stufe {
    /// feste Staerke der Stufe (nil: Auto wird gemessen, die eigene stellt man ein)
    public var staerke: Double? { self == .auto || self == .eigene ? nil : STUFEN[self]?.0 }
}
// --auto: Mittelwert des Rausch-Index an 20 Stellen, stufenlos 0,55 + 0,15 * (Index - 1), 0,55 ... 1,0;
// bei Quellen bis 1920x1080 Index / 2,0 (gemessen an 6 4K-Filmen, auf 1080p verkleinert)
let AUTO_BASIS = 0.55, AUTO_STEIGUNG = 0.15, AUTO_MIN = 0.55, AUTO_MAX = 1.0, AUTO_TEILER_1080 = 2.0
/// Farbe der Quelle - feste Begriffe statt freier Texte (bis 1.3.2 "pq"/"hlg"/"sdr" als Text: ein Tippfehler stuerzte die App
/// ab, der Compiler sah ihn nicht). Rohwert = Schalter fuer vtenc (--farbe).
public enum Farbe: String, Sendable {
    case pq, hlg, sdr
    /// ffprobe color_transfer der Ausgabe
    var transfer: String { switch self { case .pq: return "smpte2084"; case .hlg: return "arib-std-b67"; case .sdr: return "bt709" } }
    /// mkvmerge: Primaries, Transfer, Matrix (ISO/IEC 23091-2)
    var mkvCodes: (Int, Int, Int) { switch self { case .pq: return (9, 16, 9); case .hlg: return (9, 18, 9); case .sdr: return (1, 1, 1) } }
    var name: String { switch self { case .pq: return "HDR10"; case .hlg: return "HLG"; case .sdr: return "SDR (BT.709)" } }
}

/// Farbkennung einer SDR-Quelle (H.273-Nummern). Die Bildwerte werden nicht umgerechnet, also muss die Kennung der Quelle in die
/// Ausgabe (bis 1.4.2 stand dort immer BT.709 - Quellen in BT.601, z. B. von DVD, zeigten falsche Farben; gemessen 21.12.).
/// Ohne Angabe gilt die uebliche Regel nach Bildgroesse (wie HandBrake): ab 1280 breit oder 720 hoch BT.709, sonst BT.601
/// (576 Zeilen und mehr = PAL). 5/6 = BT.601 PAL/NTSC; die Matrix beider ist gleich und heisst hier immer 6.
public struct SDRFarbe: Sendable {
    public let primaries: Int, matrix: Int
    public init(prim: String, matrix m: String, w: Int, h: Int) {
        let hd = w >= 1280 || h >= 720, sd = h >= 576 ? 5 : 6
        let p = ["bt709": 1, "bt470bg": 5, "smpte170m": 6, "smpte240m": 6][prim]
        matrix = ["bt709": 1, "bt470bg": 6, "smpte170m": 6][m] ?? (p.map { $0 == 1 ? 1 : 6 } ?? (hd ? 1 : 6))
        primaries = p ?? (matrix == 1 ? 1 : m == "bt470bg" ? 5 : m == "smpte170m" ? 6 : sd)
    }
    public var ist601: Bool { matrix == 6 }
    /// ffprobe color_space der Ausgabe
    var matrixName: String { ist601 ? "smpte170m" : "bt709" }
}

/// Klasse der Quelle; Rohwert = Schluessel in erfahrung.json (bleibt "4k"/"1080")
public enum Klasse: String, Sendable {
    case uhd = "4k", hd = "1080"
    /// Qualitaet ohne Preset (Kommandozeile): 68 fuer 4K, 43 fuer Quellen bis 1920x1080
    public var qualitaet: Double { self == .uhd ? 0.68 : 0.43 }
}

/// Woraus Dolby Vision erzeugt wird (Quelle ohne Dolby Vision)
public enum DVErzeugung: String, Sendable { case hdr10plus, messung }
public let SEGMENTE = 2          // gleichzeitige Abschnitte in vtenc (M4/M5 Pro gemessen: 2 ist die beste Wahl)

public struct Optionen: Sendable {
    public var stufe: Stufe = .leicht
    public var dv = false                 // --dv: Dolby Vision aus eigener Messung fuer reine HDR10-Filme
    public var dvAus = false              // App: Haekchen abgewaehlt -> auch aus HDR10+ nichts erzeugen
    public var zuschnitt = true           // false = --kein-zuschnitt
    public var segmente = SEGMENTE
    public var segmenteAuto = false       // App: Abschnittszahl aus der Tempo-Messung dieses Macs (misst beim ersten Mal)
    public var qualitaet: Double?         // 0...1 (Preset); nil = nach der Aufloesung
    public var eigeneStaerke = 0.7        // Stufe "eigene"
    public var sprachen = ["de"]          // gewuenschte Sprachen (ISO 639-1), die liebste zuerst
    public var sonstStandard = false      // keine passende Tonspur: Standard-Tonspur der Datei nehmen statt ablehnen
    public var tonWahl = TonWahl.bestePlus51
    public var untertitelWahl = UntertitelWahl.erzwungen
    public var zusatz = "_refined"        // Dateiname: <Film><zusatz>.mkv
    public var ton: [Int]?                // --ton 1,2
    public var untertitel: String?        // --untertitel 10|keine
    public var ziel: String?              // Ausgabedatei
    public var zielErsetzen = false       // App: "Ersetzen" gewaehlt - eine vorhandene Zieldatei wird ersetzt (sonst nie)
    public var behalten = false
    public var nurAnzeigen = false
    public var tempBasis = Platz.wurzel
    public init() {}
}

/// Was die Analyse ueber die Quelle weiss (unabhaengig von Haekchen und Stufe). Die JSON-Werte aendert nach dem Einlesen niemand mehr.
public struct Fakten: @unchecked Sendable {
    public let w: Int, h: Int
    public let fps: String
    public let codec: String
    public let bits: Int
    public let klasse: Klasse
    public let farbe: Farbe
    public let farbeText: String
    public let dvProfil: Int              // 0 = keins
    public let hdr10plus: Bool
    public let mastering: Mastering?
    public let cll: (Int, Int)?
    public let dauer: Double
    public let bytes: Int64               // Dateigroesse der Quelle (aus der Analyse; keine eigene Groessenabfrage mehr)
    public let startZeit: Double          // Startzeit der Datei (ffprobe format) - fuer die Pruefwerte aus dem Einlesen
    public let balken: Raender
    public let balkenStellen: Int
    public var rauschMittel: Double?
    public var rauschEinzeln: [Double]
    public let spuren: [Spur]
    public var kapitel: Int { mkv.a("chapters").reduce(0) { $0 + $1.i("num_entries") } }
    /// Seitenverhaeltnis der Bildpunkte (nil = quadratisch)
    public var bildpunkt: (Int, Int)? { bildpunktAus(v) }
    /// Gemeinsamer Vorlauf (s): so spaet beginnt die ganze Datei. ffmpeg zieht ihn beim Einlesen von allen Spuren gleich ab, die Ausgabe
    /// beginnt bei 0. Eine Datei, die vor 0 beginnt, hat keinen Vorlauf.
    public var vorlauf: Double { startZeit > 0.001 ? startZeit : 0 }
    /// Beginn des Videos ohne den Vorlauf (s); > 0: das Video beginnt nach dem Ton
    public var videoStart: Double { let s = (Double(v.s("start_time") ?? "0") ?? 0) - vorlauf; return s > 0.001 ? s : 0 }
    /// Anzeigegroesse eines Bilds mit w x h Bildpunkten (die laengere Seite waechst, nichts wird kleiner)
    public func anzeige(_ w: Int, _ h: Int) -> (Int, Int) {
        guard let (a, b) = bildpunkt else { return (w, h) }
        return a > b ? (Int((Double(w) * Double(a) / Double(b)).rounded()), h) : (w, Int((Double(h) * Double(b) / Double(a)).rounded()))
    }
    /// Farbkennung bei SDR (nil = HDR)
    public var sdr: SDRFarbe? {
        farbe == .sdr ? SDRFarbe(prim: v.s("color_primaries") ?? "", matrix: v.s("color_space") ?? "", w: w, h: h) : nil
    }
    var istMatroska: Bool { ["Matroska", "WebM"].contains(mkv.o("container").s("type") ?? "") }
    /// ffprobe scheiterte an der Datei (defekte Bild-Untertitel), die Angaben kommen aus einem Ausschnitt
    public var defekt = false
    let mkv: JSON
    let v: JSON
}

/// Entscheidungen fuer den Lauf (aus Fakten + Optionen).
public struct Plan: Sendable {
    public var dvErzeugen: DVErzeugung?   // nil = keins erzeugen
    public var qualitaet: Double
    public var staerke: Double
    public var stufeText: String
    public var zuschnitt: Raender?        // nil = nicht zuschneiden
    public var ton: [Spur]
    public var untertitel: [Spur]
    /// von Hand oder als "nur erzwungene" gewaehlt: der Untertitel zaehlt als erzwungen
    public var optionUntertitelErzwungen = false
    public var utHinweis: String
    public var ziel: String
    public var zielW: Int, zielH: Int
}
