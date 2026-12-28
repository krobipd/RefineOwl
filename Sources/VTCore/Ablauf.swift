// Hauptablauf: Analyse (Protokoll bis "Ziel:") und Kodierung Schritt 1-6.
import Foundation
import Darwin

// --- Einstellungen und Konstanten --------------------------------------------------------------------------------

/// Stufen, gemessen: 0,55 = NLMeans Light, 0,75 = etwa Strong, 1,0 = staerker
public enum Stufe: String, CaseIterable, Codable, Sendable { case auto, aus, leicht, mittel, stark, eigene }
let STUFEN: [Stufe: (Double, String)] = [.aus: (0.0, "aus = nur kodieren, --kein-entrauschen"), .leicht: (0.55, "normal = NLMeans Light"), .mittel: (0.75, "mittel = etwa HandBrake Strong"),
                                         .stark: (1.0, "stark = staerker als HandBrake"), .eigene: (0.7, "eigene Staerke")]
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

public struct Optionen {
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

/// Was die Analyse ueber die Quelle weiss (unabhaengig von Haekchen und Stufe).
public struct Fakten {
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
    /// Beginn des Videos in der Datei (s); > 0: das Video beginnt nach dem Ton
    public var videoStart: Double { let s = Double(v.s("start_time") ?? "0") ?? 0; return s > 0.001 ? s : 0 }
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
public struct Plan {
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

/// Laufende Programme, damit "Abbrechen" sie beenden kann.
/// Abbrechen: jede Gruppe kennt ihre laufenden Programme. CLI und Einzelfilm nutzen `shared`; im Stapel laeuft jeder
/// Teilablauf mit eigener Gruppe (`fuer { }`), damit z. B. ein vorab eingelesener Film einzeln verworfen werden kann.
/// Der Code darunter fragt `Abbruch.aktuell` = Gruppe des laufenden Threads (Teilablaeufe sind synchron, ein Thread).
public final class Abbruch: @unchecked Sendable {
    public static let shared = Abbruch()
    public init() {}
    public static var aktuell: Abbruch { (Thread.current.threadDictionary["vtAbbruch"] as? Abbruch) ?? shared }
    public func fuer<T>(_ arbeit: () throws -> T) rethrows -> T {
        let d = Thread.current.threadDictionary
        let alt = d["vtAbbruch"]
        d["vtAbbruch"] = self
        defer { d["vtAbbruch"] = alt }
        return try arbeit()
    }
    private let lock = NSLock()
    private var aktive: [ObjectIdentifier: Process] = [:]
    public private(set) var abgebrochen = false
    /// Programm anmelden; ist schon abgebrochen, wird es sofort beendet (sonst liefe ein nach "Abbrechen" gestartetes weiter)
    public func an(_ p: Process) {
        lock.lock(); aktive[ObjectIdentifier(p)] = p; let ab = abgebrochen; lock.unlock()
        if ab && p.isRunning { p.terminate() }
    }
    public func ab(_ p: Process) { lock.lock(); aktive[ObjectIdentifier(p)] = nil; lock.unlock() }
    public func zuruecksetzen() { lock.lock(); abgebrochen = false; lock.unlock() }
    public func abbrechen() {
        lock.lock(); abgebrochen = true; let ps = Array(aktive.values); lock.unlock()
        for p in ps where p.isRunning { p.terminate() }
    }
    public func pruefe() throws { if abgebrochen { throw VTFehler("abgebrochen", art: .abgebrochen) } }
}

// --- Kapitel (MKV) ------------------------------------------------------------------------------------------------

/// Kapitel einer MKV-Quelle als XML sichern, nur die Standard-Fassung (Edition): die mit EditionFlagDefault 1, sonst die erste
/// (Matroska-Regel). Eine Quelle mit einer Fassung wird 1:1 uebernommen.
func standardKapitelSichern(_ quelle: String, _ ziel: String, _ alle: String) throws {
    try lauf(["mkvextract", quelle, "chapters", alle], speicher: true)
    let doc = try XMLDocument(contentsOf: URL(fileURLWithPath: alle))
    guard let wurzel = doc.rootElement() else { throw VTFehler("Kapitel der Quelle nicht lesbar", art: .programm, programm: "mkvextract") }
    let fassungen = wurzel.elements(forName: "EditionEntry")
    let standard = fassungen.first { $0.elements(forName: "EditionFlagDefault").first?.stringValue == "1" } ?? fassungen.first
    // Testschalter VT_TEST_KAPITEL_ALLE=1: alle Fassungen behalten - die Pruefung muss anschlagen
    if Testschalter.wert("KAPITEL_ALLE") != "1" { for f in fassungen where f !== standard { f.detach() } }
    try doc.xmlData(options: .nodePrettyPrint).write(to: URL(fileURLWithPath: ziel))
    try? FileManager.default.removeItem(atPath: alle)
}

/// Zahl der Fassungen und je Kapitel "Anfang Name" (auch Unterkapitel) einer mkvextract-Kapiteldatei - fuer die Pruefung
func kapitelListe(_ pfad: String) throws -> (fassungen: Int, kapitel: [String]) {
    let doc = try XMLDocument(contentsOf: URL(fileURLWithPath: pfad))
    let fassungen = doc.rootElement()?.elements(forName: "EditionEntry") ?? []
    let kapitel = try doc.nodes(forXPath: "//ChapterAtom").compactMap { $0 as? XMLElement }.map { a in
        (a.elements(forName: "ChapterTimeStart").first?.stringValue ?? "") + " "
            + (a.elements(forName: "ChapterDisplay").first?.elements(forName: "ChapterString").first?.stringValue ?? "")
    }
    return (fassungen.count, kapitel)
}

// --- Kodierer -----------------------------------------------------------------------------------------------------

public final class Kodierer {
    public private(set) var quelle: String
    public var optionen: Optionen
    public let protokoll: Protokoll
    public let vtenc: String
    public let version: String
    public private(set) var fakten: Fakten?
    public private(set) var plan: Plan?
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

    /// Analyse mit Protokoll (bis "Ziel:"). Misst das Rauschen nur bei Stufe auto. Keine eigene Zeitgrenze:
    /// gewartet wird, solange macOS wartet; Abbrechen beendet das Warten sofort.
    @discardableResult
    public func analysiere() throws -> (Fakten, Plan?) {
        do {
            aktuellerSchritt = .analyse
            try Testschalter.pruefe(.analyse)
            return try analysiereInnen()
        } catch { throw protokolliere(error) }
    }

    func analysiereInnen() throws -> (Fakten, Plan?) {
        let src = quelle, a = optionen
        guard let da = Erreichbarkeit.pruefe(src) else { throw VTFehler("abgebrochen", art: .abgebrochen) }
        if da != .ja { throw VTFehler("Quelle nicht gefunden: " + src, anzeige: "Quelle nicht gefunden: \(src)", art: .nichtErreichbar) }
        kopfZeile()
        // Fortschritt: Teilschritte berechnet (Dauer erst nach dem 2. Aufruf bekannt -> bis dahin mit Balkensuche gerechnet)
        var gesamt = analyseTeilschritte(dauer: nil, rauschen: a.stufe == .auto, vorschau: analyseMitVorschau)
        let melde = { (teil: AnalyseTeil, stelle: Int, von: Int, erledigt: Int) in
            self.protokoll.melde(.analyse(teil, stelle: stelle, von: von, erledigt: erledigt, gesamt: gesamt))
        }
        melde(.quelle, 0, 0, 0)
        let q = try leseQuelle(src, zwischen: a.tempBasis) { n in melde(.quelle, 0, 0, n) }
        if let g = q.ersatzweg { log("HINWEIS: ffprobe scheitert an der Datei (\(g)) - Angaben aus einem 2-s-Ausschnitt ohne Untertitel") }
        let v = q.v
        var sd = q.sd
        let w = v.i("width"), h = v.i("height")
        let fps = bildrate(v)
        let codec = v.s("codec_name") ?? "", pix = v.s("pix_fmt") ?? ""
        // 8 und 10 bit, HEVC und H.264; Ausgabe immer HEVC Main10
        if !["hevc", "h264"].contains(codec) || !["yuv420p10le", "p010le", "yuv420p", "yuvj420p"].contains(pix) {
            throw VTFehler("nur HEVC/H.264 in 4:2:0 mit 8 oder 10 bit (Quelle: \(v.s("codec_name") ?? "None") \(v.s("pix_fmt") ?? "None"))",
                           anzeige: "Videoformat nicht unterstützt (\(v.s("codec_name") ?? "?") \(v.s("pix_fmt") ?? "?")) – nur HEVC oder H.264 mit 8 oder 10 Bit", art: .quelleUngeeignet)
        }
        let bits = ["yuv420p10le", "p010le"].contains(pix) ? 10 : 8
        if let fo = v.s("field_order"), ["tt", "bb", "tb", "bt"].contains(fo) {
            throw VTFehler("Zeilensprung-Video (interlaced, \(fo)) wird nicht unterstuetzt", anzeige: "Zeilensprung-Video (interlaced) wird nicht unterstützt", art: .quelleUngeeignet)
        }
        let klasse: Klasse = (w <= 1920 && h <= 1080) ? .hd : .uhd
        let trc = v.s("color_transfer").flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        let prim = v.s("color_primaries").flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        var (dvp, _, _) = dvInfo(sd)
        if dvp != 0 && Testschalter.wert("OHNE_QUELL_DV") == "1" {
            log("TEST: Dolby Vision der Quelle wird ignoriert (VT_TEST_OHNE_QUELL_DV)")
            dvp = 0
        }
        // Profil 5: kein HDR10 im Bild, die Farbangaben fehlen. Kennung und HDR10-Werte stehen in den Dolby-Vision-Daten selbst (auch bei
        // Dolby Vision ohne Angabe im Container). Das Bild wird beim Kodieren umgerechnet, siehe DolbyVision5.swift.
        var probe: DV5Probe?
        if (dvp == 5 || dvp == -1) && codec == "hevc" {
            let p = try DV5Probe(src, zwischen: a.tempBasis)
            if let s = try p.stueck("0", bilder: 1, was: "Dolby Vision") {
                if s.rpu[0].i("dovi_profile") == 5 { dvp = 5; probe = p; sd += DV5Probe.hdr10Angaben(s.rpu[0]) }
            }
            if dvp == 5 && probe == nil { throw VTFehler("Dolby Vision Profil 5: Daten nicht lesbar", art: .programm, programm: "dovi_tool") }
        }
        let farbe: Farbe
        if dvp == 5 || trc == "smpte2084" { farbe = .pq }
        else if trc == "arib-std-b67" { farbe = .hlg }
        else if ["unknown", "bt709", "smpte170m", "bt470bg", "gamma22", "gamma28", "iec61966-2-1"].contains(trc)
                    && ["unknown", "bt709", "smpte170m", "bt470bg", "smpte240m"].contains(prim) { farbe = .sdr }
        else { throw VTFehler("unbekannte Farbangabe der Quelle (\(prim)/\(trc))", anzeige: "Unbekannte Farbangabe der Quelle (\(prim)/\(trc))", art: .quelleUngeeignet) }
        if farbe != .sdr && prim != "bt2020" && dvp != 5 {
            throw VTFehler("HDR ohne BT.2020-Farbraum (\(prim)/\(trc)) wird nicht unterstuetzt", anzeige: "HDR ohne BT.2020-Farbraum wird nicht unterstützt", art: .quelleUngeeignet)
        }
        let ist601 = farbe == .sdr && SDRFarbe(prim: prim, matrix: v.s("color_space") ?? "", w: w, h: h).ist601
        let farbeText = (ist601 ? "SDR (BT.601)" : farbe.name) + (bits == 8 ? ", 8 bit" : "")
        let st = Double(v.s("start_time") ?? "0") ?? 0
        // spaeter Beginn (Video nach dem Ton) geht seit 1.5.0 ueber die Zeitstempel der Bilder; vor 0 oder eine Datei, die selbst nicht
        // bei 0 beginnt (Fernsehmitschnitt), weiter nicht
        if st < -0.001 || abs(q.startZeit) > 0.001 && abs(st) > 0.001 { throw VTFehler("Video beginnt nicht bei 0 (\(v.s("start_time") ?? "") s) - Ton/Bild wuerde verschoben", anzeige: "Das Video beginnt nicht bei 0 – Ton und Bild würden verschoben", art: .quelleUngeeignet) }
        let (master, cll) = farbe != .sdr ? hdr10Werte(sd) : (nil, nil)
        let hdr10p = farbe == .pq && codec == "hevc" && sd.contains { ($0.s("side_data_type") ?? "").contains("2094-40") }
        log("Video: \(w)x\(h), \(fps) fps, \(dvp == 5 ? "10 bit" : farbeText)\(hdr10p ? ", HDR10+" : "")\(dvp != 0 ? ", Dolby Vision Profil \(dvp)" : "")\(dvp == 7 ? " (wird nach 8.1 gewandelt - UNGETESTET)" : dvp == 5 ? " (Bild wird in HDR10 umgerechnet, Dolby Vision wird 8.1)" : "")")
        let dauer = q.dauer
        gesamt = analyseTeilschritte(dauer: dauer, rauschen: a.stufe == .auto, vorschau: analyseMitVorschau)
        let (balken, stellen) = dauer > 10
            ? try erkenneBalken(src, dauer, w, h, probe) { k in melde(.balken, k, MESSSTELLEN, 3 + k - 1) }
            : (Raender(), 0)
        var f = Fakten(w: w, h: h, fps: fps, codec: codec, bits: bits, klasse: klasse,
                       farbe: farbe, farbeText: farbeText, dvProfil: dvp, hdr10plus: hdr10p, mastering: master, cll: cll, dauer: dauer,
                       bytes: q.bytes, startZeit: q.startZeit,
                       balken: balken, balkenStellen: stellen, rauschMittel: nil, rauschEinzeln: [], spuren: q.spuren, defekt: q.ersatzweg != nil, mkv: q.mkv, v: v)
        let dvE = dvEntscheidung(f, a)
        if nurMessen {
        } else if dvp == 0 && farbe == .pq {
            if dvE.1 { log("Dolby Vision: wird NICHT erzeugt - die Quelle hat keine Mastering-Werte (HDR10)") }
            else if dvE.0 == .hdr10plus { log("Dolby Vision: wird aus HDR10+ und eigener Messung erzeugt (Profil 8.1)") }
            else if dvE.0 == .messung { log("Dolby Vision: wird aus eigener Messung erzeugt (Profil 8.1, --dv)") }
            else { log("Dolby Vision: keins (mit --dv aus eigener Messung erzeugen)") }
        } else if a.dv {
            log("--dv ohne Wirkung: " + (dvp != 0 ? "die Quelle hat schon Dolby Vision" : "nur fuer HDR10-Filme"))
        }
        if a.stufe == .auto {
            log("Automatik: messe Rauschen an \(MESSSTELLEN) Stellen ...")
            let vorher = 3 + (dauer > 10 ? MESSSTELLEN : 0)
            let (m, e) = try messeRauschen(src, dauer, w, h, balken, probe) { k in melde(.rauschen, k, MESSSTELLEN, vorher + k - 1) }
            f.rauschMittel = m; f.rauschEinzeln = e
            if let m = m {
                log("    Rausch-Index Quelle \(f2(m)) (Mittel aus \(e.count) Stellen: \(e.map { f2($0) }.joined(separator: " ")))")
            } else {
                log("    zu wenige auswertbare Bilder (\(e.count)) - nehme normal")
            }
        }
        fakten = f
        if nurMessen { return (f, nil) }
        let pb = planeBild(f, a)
        log("Entrauschen: Apple-Filter \(f2(pb.staerke)) (\(pb.stufeText)\(a.stufe == .auto ? ", automatisch" : ""))")
        let (ob, un, li, re) = (balken.oben, balken.unten, balken.links, balken.rechts)
        if balken.nennenswert {
            if pb.zuschnitt == nil {
                log("Balken: oben \(ob), unten \(un), links \(li), rechts \(re) px (\(stellen) Stellen) - bleiben (--kein-zuschnitt)")
            } else {
                log("Balken: oben \(ob), unten \(un), links \(li), rechts \(re) px (\(stellen) Stellen) - werden weggeschnitten -> \(pb.zielW)x\(pb.zielH)")
            }
        } else {
            log("Balken: keine (\(stellen) Stellen)")
        }
        let p = try planen(f, a)
        logPlan(p)
        log("Ziel: " + p.ziel)
        plan = p
        return (f, p)
    }

    /// (Erzeugungsart, fehlende Mastering-Werte?)
    func dvEntscheidung(_ f: Fakten, _ a: Optionen) -> (DVErzeugung?, Bool) {
        guard f.dvProfil == 0 && f.farbe == .pq && !a.dvAus else { return (nil, false) }
        let art: DVErzeugung? = f.hdr10plus ? .hdr10plus : a.dv ? .messung : nil
        if art != nil && f.mastering == nil { return (nil, true) }
        return (art, false)
    }

    struct BildPlan { var staerke: Double; var stufeText: String; var zuschnitt: Raender?; var zielW: Int; var zielH: Int }

    /// Staerke und Zuschnitt (ohne Protokoll)
    func planeBild(_ f: Fakten, _ a: Optionen) -> BildPlan {
        var (staerke, stufeText) = STUFEN[a.stufe == .auto ? .leicht : a.stufe]!
        if a.stufe == .eigene { staerke = pyRound2(min(1, max(0.05, a.eigeneStaerke))) }
        if a.stufe == .auto, let m = f.rauschMittel {
            let wert = f.klasse == .hd ? m / AUTO_TEILER_1080 : m
            staerke = pyRound2(min(AUTO_MAX, max(AUTO_MIN, AUTO_BASIS + AUTO_STEIGUNG * (wert - 1.0))))
            stufeText = "stufenlos aus Rausch-Index \(f2(m))" + (f.klasse == .hd ? " (1080p, entspricht 4K-Wert \(f2(wert)))" : "")
        }
        if !filterMoeglich && staerke > 0 { staerke = 0; stufeText = "aus = dieser Mac hat Apples Rauschfilter nicht" }
        let zuschnitt: Raender? = f.balken.nennenswert && a.zuschnitt ? f.balken : nil
        let zw = f.w - (zuschnitt.map { $0.links + $0.rechts } ?? 0), zh = f.h - (zuschnitt.map { $0.oben + $0.unten } ?? 0)
        return BildPlan(staerke: staerke, stufeText: stufeText, zuschnitt: zuschnitt, zielW: zw, zielH: zh)
    }

    /// Entscheidungen aus Fakten und Optionen (ohne Protokoll) - die Oberflaeche ruft das nach jeder Aenderung.
    public func planen(_ f: Fakten, _ a: Optionen) throws -> Plan {
        let pb = planeBild(f, a)
        var ton: [Spur]
        if let ids = a.ton {
            var sel: [Int: Spur] = [:]
            for s in f.spuren where s.typ == "audio" { sel[s.id] = s }
            if ids.contains(where: { sel[$0] == nil }) { throw VTFehler("--ton: unbekannte Tonspur", art: .quelleUngeeignet) }
            ton = ids.map { sel[$0]! }
        } else {
            ton = waehleTon(f.spuren, sprachen: a.sprachen, wahl: a.tonWahl, sonstStandard: a.sonstStandard)
            if ton.isEmpty {
                let audio = f.spuren.filter { $0.typ == "audio" }
                if audio.isEmpty { throw VTFehler("die Quelle hat keine Tonspur", anzeige: "Der Film hat keine Tonspur", art: .quelleUngeeignet) }
                let spuren = audio.map { "  " + spurText($0) }.joined(separator: "\n")
                let anzeige = audio.map { "• " + spurAnzeige($0) }.joined(separator: "\n")   // Punkt statt Einrueckung: Leerzeichen am Zeilenanfang fielen in ar/he weg
                throw VTFehler("keine Tonspur in den gewaehlten Sprachen (\(a.sprachen.joined(separator: ", "))):\n" + spuren,
                               anzeige: "Keine Tonspur in deinen Sprachen gefunden:\n\(anzeige)", art: .tonSprache)
            }
        }
        var ut: [Spur] = [], utHinweis = ""
        if let u = a.untertitel {
            if u == "keine" { utHinweis = "von Hand: keine" }
            else {
                ut = f.spuren.filter { $0.typ == "subtitles" && $0.id == Int(u) }
                if ut.isEmpty { throw VTFehler("--untertitel: unbekannte Spur", art: .quelleUngeeignet) }
            }
        } else {
            (ut, utHinweis) = waehleUntertitel(f.spuren, tonSprache: ton.first?.code ?? "", sprachen: a.sprachen, wahl: a.untertitelWahl, defekt: f.defekt)
        }
        let ziel = a.ziel.map { ($0 as NSString).standardizingPath.hasPrefix("/") ? ($0 as NSString).standardizingPath
            : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent($0) }
            ?? ((quelle as NSString).deletingLastPathComponent as NSString).appendingPathComponent(Platz.passenderName(base, a.zusatz + ".mkv"))
        return Plan(dvErzeugen: dvEntscheidung(f, a).0, qualitaet: min(1, max(0.01, a.qualitaet ?? f.klasse.qualitaet)), staerke: pb.staerke, stufeText: pb.stufeText, zuschnitt: pb.zuschnitt, ton: ton,
                    untertitel: ut, optionUntertitelErzwungen: a.untertitel != nil || a.untertitelWahl == .erzwungen, utHinweis: utHinweis, ziel: ziel, zielW: pb.zielW, zielH: pb.zielH)
    }

    public struct Ergebnis { public let ziel: String; public let bytes: Int64; public let sekunden: Double }

    /// App: Analyse eines anderen Kodierers uebernehmen (keine zweite Messung) und die Entscheidungen ins eigene Protokoll
    /// schreiben, damit die Protokolldatei des Laufs vollstaendig ist.
    public func uebernimm(von k: Kodierer) throws {
        guard let f = k.fakten, let p = k.plan else { throw VTFehler("erst analysieren", art: .intern) }
        fakten = f; plan = p
        kopfZeile()
        log("Video: \(f.w)x\(f.h), \(f.fps) fps, \(f.dvProfil == 5 ? "10 bit" : f.farbeText)\(f.hdr10plus ? ", HDR10+" : "")\(f.dvProfil != 0 ? ", Dolby Vision Profil \(f.dvProfil)" : "")")
        if let d = p.dvErzeugen { log("Dolby Vision: wird erzeugt (\(d == .hdr10plus ? "aus HDR10+ und eigener Messung" : "aus eigener Messung"))") }
        if let m = f.rauschMittel { log("    Rausch-Index Quelle \(f2(m)) (Mittel aus \(f.rauschEinzeln.count) Stellen)") }
        log("Entrauschen: Apple-Filter \(f2(p.staerke)) (\(p.stufeText)\(optionen.stufe == .auto ? ", automatisch" : ""))")
        let (ob, un, li, re) = (f.balken.oben, f.balken.unten, f.balken.links, f.balken.rechts)
        log("Balken: oben \(ob), unten \(un), links \(li), rechts \(re) px (\(f.balkenStellen) Stellen)" +
            (p.zuschnitt != nil ? " - werden weggeschnitten -> \(p.zielW)x\(p.zielH)" : ob + un + li + re > 0 ? " - bleiben" : ""))
        logPlan(p)
        log("Ziel: " + p.ziel)
    }

    func logPlan(_ p: Plan) {
        log(String(format: "Qualitaet: %.0f", p.qualitaet * 100))
        for (i, s) in p.ton.enumerated() { log("Ton \(i + 1): \(spurText(s))") }
        for s in p.untertitel { log("Untertitel: \(spurText(s))") }
        if p.untertitel.isEmpty || !p.utHinweis.isEmpty { log("Untertitel: \(p.utHinweis)") }
    }

    /// Schritt 1-6. Vorher analysiere() (und ggf. planen() mit geaenderten Optionen -> setzePlan).
    public func setzePlan(_ p: Plan) { plan = p }

    /// Platz fuer die Teile (Stapel): was andere laufende Filme noch brauchen werden (Bytes); CLI/Einzelfilm 0.
    public var platzVorbehalt: () -> Int64 = { 0 }
    /// Kodieren: unter Platz.boden darf die App zuerst Vorab-Eingelesenes verwerfen (true = etwas wird frei gemacht). Wird aus
    /// dem Faden des Platzwaechters gerufen.
    public var platzKnapp: (() -> Bool)?
    /// Verschieben: Name der .part-Datei merken, bevor kopiert wird (nil = keine mehr); `altePart` = gemerkte .part-Datei eines
    /// frueheren Versuchs fuer genau diesen Film - wird vor dem neuen Versuch geloescht (nach einem Absturz blieb sie bis 1.3.2 liegen)
    public var partMerken: ((String?) -> Void)?
    public var altePart: String?

    /// Zwischenordner dieses Laufs (die App misst darin schon waehrend des Einlesens, was belegt ist)
    public var tmpPfad: String { (optionen.tempBasis as NSString).appendingPathComponent(stamp + "-" + Platz.passenderName(String(base.prefix(40)), "", bytes: 160)) }

    // --- Schritte, Fehler, Protokoll ---------------------------------------------------------------------------------

    /// zuletzt begonnener Schritt (fuer Fehlermeldung und Protokoll)
    public internal(set) var aktuellerSchritt: Schritt?
    /// zuletzt angelegter Zwischenstand - scheitert Teil 1, holt die App ihn hier ab (Fortsetzen) bzw. die CLI raeumt ihn weg
    public private(set) var letzteArbeit: Arbeit?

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

    // --- Teil 1 ---------------------------------------------------------------------------------------------------

    /// Teil 1: Platz pruefen (Quelle x 1,02 + Reserve - was andere noch brauchen), Einlesen (ein Lesedurchgang), DV/HDR10+
    /// sichern. Mit `fortsetzen:` geht ein abgebrochener Teil 1 weiter (vollstaendig Eingelesenes bleibt).
    /// `start`/`wartezeitBisher`: Beginn des Films und bisherige Wartezeit (App: nach einem wiederholten Einlesen zaehlt die
    /// Dauer ab dem ersten Versuch, ohne Wartezeiten - gleich wie "vergangen" in der Statusanzeige).
    public func vorbereiten(start tStart: Date = Date(), wartezeitBisher: Double = 0, fortsetzen alt: Arbeit? = nil) throws -> Arbeit {
        do {
            guard let f = fakten, let p = plan else { throw VTFehler("erst analysieren", art: .intern) }
            if let w = alt, !w.aufgeraeumt, FileManager.default.fileExists(atPath: w.tmp) {
                w.weiter()
                log("Fortsetzen: " + (w.eingelesen ? "Eingelesenes ist vollstaendig, weiter mit dem Sichern" : "Einlesen beginnt neu"))
                do { try vorbereitenInnen(f, p, w) } catch { w.pauseSeit = Date(); throw error }
                w.pauseSeit = Date()
                return w
            }
            let a = optionen, ziel = p.ziel
            // Gibt es die Zieldatei schon? Gewartet wird, solange macOS wartet (haengt der Zielordner, beginnt das Einlesen erst,
            // wenn er antwortet). Nach "Ersetzen" (optionen.zielErsetzen) darf sie da sein.
            guard let zielDa = Erreichbarkeit.pruefe(ziel) else { throw VTFehler("abgebrochen", art: .abgebrochen) }
            if zielDa == .ja && !a.zielErsetzen {
                throw VTFehler("Ziel existiert schon: " + ziel, anzeige: "Das Ziel gibt es schon: \(ziel)", art: .zielVorhanden)
            }
            let groesse = f.bytes   // aus der Analyse (keine eigene Groessenabfrage auf der Quelle)
            try FileManager.default.createDirectory(atPath: a.tempBasis, withIntermediateDirectories: true)
            let frei = Platz.frei(a.tempBasis) - platzVorbehalt()
            let braucht = Int64(Double(groesse) * 1.02) + Platz.reserve
            if frei < braucht {
                throw VTFehler(String(format: "zu wenig Platz in %@: %.0f GB frei, gebraucht ~%.0f GB", a.tempBasis, Double(frei) / 1e9, Double(braucht) / 1e9),
                               anzeige: "Zu wenig Platz: \(groesseText(frei)) frei, gebraucht etwa \(groesseText(braucht))", art: .platzMac)
            }
            let tmp = tmpPfad
            try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: false)
            let w = Arbeit(tmp: tmp, start: tStart)
            w.wartezeit = wartezeitBisher
            letzteArbeit = w
            do {
                try vorbereitenInnen(f, p, w)
            } catch {
                // vollstaendig Eingelesenes behalten (Fortsetzen ohne neues Einlesen), sonst weg
                if w.eingelesen && !Abbruch.aktuell.abgebrochen { w.pauseSeit = Date() } else { aufraeumen(w) }
                throw error
            }
            w.pauseSeit = Date()
            return w
        } catch { throw protokolliere(error) }
    }

    func vorbereitenInnen(_ f: Fakten, _ p: Plan, _ w: Arbeit) throws {
        let src = quelle
        let T = w.T
        if !w.eingelesen {
            // 1) EIN Lesedurchgang von der Quelle: Video verlustfrei nach MOV, Ton/Untertitel/Kapitel nach aux.mka
            let t = Date()
            log("1/6 Video umpacken (verlustfrei, ein Lesedurchgang) ...")
            try schritt(.einlesen)
            var cmd1 = ["ffmpeg", "-v", "error", "-nostdin", "-y", "-progress", "pipe:1", "-nostats", "-i", src,
                        "-map", "0:v:0", "-c", "copy", "-tag:v", f.codec == "hevc" ? "hvc1" : "avc1"]
                        + (f.videoStart > 0 ? ["-output_ts_offset", String(format: "-%.6f", f.videoStart)] : []) + [T("video.mov")]
            let spuren = p.ton + p.untertitel
            for s in spuren { cmd1 += ["-map", "0:\(s.id)"] }
            // Kapitel einer MKV: nur die Standard-Fassung, per mkvextract (liest nur das Kapitel-Element, 0,05 s bei 49 GB auf einer Netzfreigabe).
            // ffmpeg legt mehrere Fassungen (Editionen) zu einer Liste zusammen und wirft dabei fast alles aus der zweiten weg
            // (gemessen: 2 x 13 Kapitel -> 14 gemischte, die Pruefung brach ab). Darum nur die Standard-Fassung.
            let mkvKapitel = f.istMatroska && f.kapitel > 0
            if mkvKapitel { try standardKapitelSichern(src, T("kapitel.xml"), T("kapitel-alle.xml")) }
            // Text-Untertitel einer MP4 -> SRT, auch fuer den Pruefwert (MP4 beginnt mit einem leeren Text)
            let utSRT = p.untertitel.enumerated().filter { $0.element.mp4Text }.flatMap { ["-c:s:\($0.offset)", "srt"] }
            if p.untertitel.contains(where: { $0.istASS }) { cmd1 += ["-map", "0:t?"] }   // Schriften
            cmd1 += ["-c", "copy"] + utSRT + ["-map_chapters", mkvKapitel ? "-1" : "0", T("aux.mka")]
            // Pruefwerte fuer Schritt 6 im SELBEN Lesedurchgang: je Ton-/Untertitelspur das erste Paket mitschreiben (framecrc,
            // 1 Paket). Bis 1.3.0 las ein zweiter Durchgang die Quelle bis zum ersten Paket jeder Spur - bei einem spaeten
            // erzwungenen Untertitel minutenlang. Danach braucht kein Schritt mehr die Quelle.
            for s in spuren { cmd1 += ["-map", "0:\(s.id)", "-c", "copy"] + (s.mp4Text ? ["-c:s", "srt"] : []) + ["-frames", "1", "-f", "framecrc", T("erst-\(s.id).crc")] }
            let meldungen = try laufMitFortschritt(cmd1, testHaengen: "einlesen") { zeile in
                if zeile.hasPrefix("out_time_us="), let us = Double(zeile.dropFirst(12)), f.dauer > 0 {
                    self.protokoll.melde(.fortschritt(.einlesen, min(1, us / 1e6 / f.dauer)))
                }
            }
            // Abgeschnittene Quelle (abgebrochener Download): ffmpeg liest bis zum Ende der Daten, endet mit 0 und meldet selbst,
            // dass die Datei vorzeitig endet - jede MKV traegt ihre Groesse im Kopf, MP4 die Lage ihrer Daten (gemessen 15.12.:
            // 60-s-Datei ohne die letzten 40 % -> 36 s gelesen, "File ended prematurely"; vollstaendig: kein solcher Satz)
            if let z = meldungen.split(separator: "\n").first(where: { $0.contains("File ended prematurely") || $0.contains("partial file") }) {
                throw VTFehler("Quelle unvollstaendig: " + z, anzeige: "Die Quelle ist unvollständig", art: .quelleUngeeignet,
                               programm: "ffmpeg", details: ende(meldungen.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
            }
            var pts: [Int: ErstesPaket] = [:]
            for s in spuren { pts[s.id] = try erstesPaketAusCRC(T("erst-\(s.id).crc"), startZeit: f.startZeit) }
            w.quellPTS = pts
            // Testschalter VT_TEST_TONVERSATZ_MS=n: Ton im Zwischenstand um n ms verschieben - die Pruefung muss anschlagen
            if let t = Testschalter.wert("TONVERSATZ_MS"), let ms = Int(t), !p.ton.isEmpty {
                try lauf(["mkvmerge", "-q", "-o", T("aux-versatz.mka"), "--sync", "0:\(ms)", T("aux.mka")], pruefen: false)
                try FileManager.default.removeItem(atPath: T("aux.mka"))
                try FileManager.default.moveItem(atPath: T("aux-versatz.mka"), toPath: T("aux.mka"))
                log("TEST: Ton um \(ms) ms verschoben (VT_TEST_TONVERSATZ_MS)")
            }
            log("    \(f0(Date().timeIntervalSince(t))) s")
            w.eingelesen = true
            try Abbruch.aktuell.pruefe()
        }
        if !w.gesichert {
            // 2) Dolby Vision / HDR10+ aus der lokalen Kopie sichern
            try schritt(.sichern)
            var rpu: String? = nil, rpuBilder = 0
            let dvp = f.dvProfil
            if dvp != 0 {
                log("2/6 Dolby-Vision-RPU sichern ...")
                func extrahiere(profil7: Bool) throws {
                    let ext = ["dovi_tool"] + (profil7 ? ["-m", "2"] : []) + ["extract-rpu", "-", "-o", T("rpu.bin")]
                    let (_, rb) = try rohr(annexB(T("video.mov")), ext, T("rpu-extract"))
                    if rb != 0 || Platz.groesse(T("rpu.bin")) == 0 {
                        try Abbruch.aktuell.pruefe()
                        throw VTFehler("RPU-Extraktion fehlgeschlagen (Fehlercode \(rb))", art: .programm, programm: "dovi_tool",
                                       details: (try? String(contentsOfFile: T("rpu-extract.b"), encoding: .utf8)).map { ende($0, 1500) })
                    }
                }
                try extrahiere(profil7: dvp == 7)
                rpu = T("rpu.bin")
                var info = try rpuInfo(rpu!)
                // Dolby Vision ohne Kennzeichnung im Container (Profil unbekannt): Profil aus den Daten selbst. Bis 1.3.2 scheiterte so
                // ein Profil-7-Film erst nach dem Kodieren an der Pruefung ("kein Profil 8").
                if dvp == -1 {
                    log("    Dolby Vision ohne Angabe im Container - Profil laut Daten: \(info.profil)")
                    // Profil 5 erkennt schon die Analyse; hier hiesse es, dass der Film mittendrin wechselt
                    if info.profil == 5 { throw VTFehler("Dolby Vision Profil 5 erst nach der Analyse erkannt", art: .programm, programm: "dovi_tool") }
                    if info.profil == 7 { try extrahiere(profil7: true); info = try rpuInfo(rpu!) }
                }
                rpuBilder = info.bilder
                let l5 = info.l5
                if dvp == 5 {
                    // Kurven je Bild fuer die Umrechnung in vtenc; die Daten selbst nach Profil 8.1 (Modus 3, Werte je Szene bleiben)
                    let (n, stuecke) = try schreibeDV5(rpu!, T("dv5.bin"), json: T("dv5.json"))
                    if n != rpuBilder { throw VTFehler("Dolby Vision Profil 5: Kurven fuer \(n) statt \(rpuBilder) Bilder", art: .pruefung) }
                    try JSONSerialization.data(withJSONObject: ["mode": 3]).write(to: URL(fileURLWithPath: T("rpu-81.json")))
                    try lauf(["dovi_tool", "editor", "-i", rpu!, "-j", T("rpu-81.json"), "-o", T("rpu-81.bin")])
                    rpu = T("rpu-81.bin")
                    info = try rpuInfo(rpu!)
                    if info.profil != 8 || info.bilder != rpuBilder { throw VTFehler("Dolby Vision: Umwandlung nach 8.1 ergab Profil \(info.profil), \(info.bilder) Bilder", art: .pruefung) }
                    log("    Profil 5 -> 8.1, \(stuecke) verschiedene Farbkurven")
                }
                log("    RPU: \(rpuBilder) Bilder, aktiver Bereich (L5): \(l5)")
                if let z = p.zuschnitt {
                    // Balken sind weg -> aktiven Bereich in der RPU auf 0 setzen (wie HandBrakes RPU-Umrechner beim Crop)
                    try JSONSerialization.data(withJSONObject: ["active_area": ["crop": true]]).write(to: URL(fileURLWithPath: T("rpu-crop.json")))
                    try lauf(["dovi_tool", "editor", "-i", rpu!, "-j", T("rpu-crop.json"), "-o", T("rpu-c.bin")])
                    rpu = T("rpu-c.bin")
                    let erw = z.l5Text
                    log("    RPU-Bildbereich auf 0 gesetzt" + (l5 == erw ? "" : " (HINWEIS: L5 war \(l5), geschnitten \(erw))"))
                }
            } else {
                log("2/6 kein Dolby Vision")
            }
            var hdr10p: String? = nil
            if f.farbe == .pq && f.codec == "hevc" {
                // Ohne HDR10+ in der Analyse ist ein Fehlschlag normal (keine Daten). Zeigte die Analyse HDR10+, darf es nicht still
                // verloren gehen (bis 1.3.2): einmal mit dem dokumentierten Schalter --skip-validation (Daten unveraendert, nur ohne
                // Pruefung gegen die Vorgabe), sonst Fehler mit Fortsetzen. --skip-reorder nie automatisch: bei anderer Ursache
                // ordnete es die Daten den falschen Bildern zu, und keine Pruefung faende das.
                func extrahiere(_ ohnePruefung: Bool) throws -> Int32 {
                    try? FileManager.default.removeItem(atPath: T("hdr10plus.json"))
                    // Testschalter HDR10P_FEHLER=1: der erste Versuch scheitert einmal; =2: beide Versuche scheitern einmal
                    if let t = Testschalter.wert("HDR10P_FEHLER"), t == "2" || !ohnePruefung,
                       Testschalter.einmal("HDR10P_FEHLER", teil: ohnePruefung ? "b" : "a") {
                        log("TEST: hdr10plus_tool scheitert absichtlich (HDR10P_FEHLER)")
                        return 1
                    }
                    let tool = ["hdr10plus_tool"] + (ohnePruefung ? ["--skip-validation"] : []) + ["extract", "-o", T("hdr10plus.json"), "-"]
                    let (_, rb) = try rohr(annexB(T("video.mov")), tool, T("hdr10p"))
                    return rb == 0 && Platz.groesse(T("hdr10plus.json")) > 0 ? 0 : max(rb, 1)
                }
                if try extrahiere(false) == 0 {
                    hdr10p = T("hdr10plus.json")
                    log("    HDR10+ gefunden und gesichert")
                } else if f.hdr10plus {
                    try Abbruch.aktuell.pruefe()
                    let grund = ((try? String(contentsOfFile: T("hdr10p.b"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    log("    HDR10+: hdr10plus_tool scheitert (\(grund.split(separator: "\n").last.map(String.init) ?? "-")) - zweiter Versuch mit --skip-validation")
                    let rb = try extrahiere(true)
                    if rb != 0 {
                        try Abbruch.aktuell.pruefe()
                        throw VTFehler("HDR10+-Daten nicht auslesbar (hdr10plus_tool, auch mit --skip-validation)", art: .programm, programm: "hdr10plus_tool",
                                       details: (try? String(contentsOfFile: T("hdr10p.b"), encoding: .utf8)).map { ende($0, 1500) })
                    }
                    hdr10p = T("hdr10plus.json"); w.hdr10pOhnePruefung = true
                    log("    HDR10+ gesichert (--skip-validation)")
                }
            }
            try Abbruch.aktuell.pruefe()
            w.rpu = rpu; w.rpuBilder = rpuBilder; w.hdr10p = hdr10p
            w.gesichert = true
        }
    }

    /// gemeinsame vtenc-Schalter fuer Kodieren und Tempo-Messung (eine Stelle statt zwei)
    func vtencBasis(_ f: Fakten, _ p: Plan, _ T: (String) -> String, aus: String, segmente: Int) -> [String] {
        var cmd = [vtenc, "--in", T("video.mov"), "--out", aus, "--staerke", pyStr(p.staerke), "--qualitaet", pyStr(p.qualitaet), "--fps", f.fps,
                   "--chroma", f.v.s("chroma_location") == "left" ? "left" : "topleft", "--segmente", String(segmente), "--farbe", f.farbe.rawValue]
        if let c = f.sdr { cmd += ["--sdrfarbe", "\(c.primaries),\(c.matrix)"] }
        if f.dvProfil == 5 { cmd += ["--dv5", T("dv5.bin")] }
        if let z = p.zuschnitt { cmd += ["--crop", z.vtencCrop] }
        if let (a, b) = f.bildpunkt { cmd += ["--bildpunkt", "\(a):\(b)"] }
        return cmd
    }

    /// ffmpeg: Videostrom einer MOV/MKV als rohes HEVC (Annex B) nach stdout - Eingabe fuer dovi_tool und hdr10plus_tool
    func annexB(_ datei: String) -> [String] {
        ["ffmpeg", "-v", "error", "-nostdin", "-i", datei, "-map", "0:v:0", "-c:v", "copy", "-bsf:v", "hevc_mp4toannexb", "-f", "hevc", "-"]
    }

    /// Zusammenfassung von `dovi_tool info -s` ("Frames: 24", "Profile: 8", "L5 offsets: top=0, ..."). Fehlt eine Pflichtzeile,
    /// ist das ein Fehler mit Meldung (bis 1.3.2 stuerzte die App bei einer geaenderten Ausgabe ab).
    func rpuInfo(_ rpu: String) throws -> (bilder: Int, profil: Int, l5: String) {
        try Kodierer.rpuInfoAus(try lauf(["dovi_tool", "info", "-i", rpu, "-s"]).ausgabe)
    }
    public static func rpuInfoAus(_ text: String) throws -> (bilder: Int, profil: Int, l5: String) {
        let zeilen = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        func wert(_ name: String) -> String? {
            zeilen.first { $0.lowercased().hasPrefix(name.lowercased() + ":") }.map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        guard let b = wert("Frames").flatMap({ Int($0) }), let p = wert("Profile").flatMap({ Int($0.prefix { $0.isNumber }) }) else {
            throw VTFehler("dovi_tool info: unerwartete Ausgabe", art: .intern, programm: "dovi_tool", details: ende(text, 1500))
        }
        return (b, p, wert("L5 offsets") ?? "keine")
    }

    /// Erstes Paket einer Spur aus der framecrc-Datei des Einlesens: pts x Zeittakt + Startzeit der Datei (ffmpeg rechnet beim
    /// Einlesen die Startzeit heraus) = der Wert, den ffprobe direkt aus der Quelle liest (Test T2 11.12.: 3 Testdateien mit
    /// spaetem Untertitel, verzoegertem und vor 0 beginnendem Ton gleich). nil = Spur ohne Paket.
    func erstesPaketAusCRC(_ datei: String, startZeit: Double) throws -> ErstesPaket? {
        let text: String
        do { text = try String(contentsOfFile: datei, encoding: .utf8) } catch { throw VTFehler("Pruefwert-Datei fehlt: \(datei)", art: .intern) }
        var takt = 0.001
        for z in text.split(separator: "\n") {
            if z.hasPrefix("#tb 0:") {
                let b = z.dropFirst(6).trimmingCharacters(in: .whitespaces).split(separator: "/")
                if b.count == 2, let n = Double(b[0]), let d = Double(b[1]), n > 0, d > 0 { takt = n / d }
                continue
            }
            if z.hasPrefix("#") || z.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let feld = z.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard feld.count >= 3, let pts = Double(feld[2]) else { throw VTFehler("Pruefwert-Datei unerwartet: \(z)", art: .intern) }
            return ErstesPaket(sekunden: pts * takt + startZeit, takt: takt)
        }
        return nil
    }

    /// Gleicher Zeitpunkt: Quelle (Einlesen) und Ausgabe (ffprobe, Sekunden als Text, "" = kein Paket) liegen im selben
    /// Zeittakt der Quelle (Abstand unter einem halben Takt)
    func gleicherZeitpunkt(_ q: ErstesPaket?, _ z: String) -> Bool {
        guard let q = q else { return z.isEmpty }
        guard let zs = Double(z) else { return false }
        // MKV speichert in Millisekunden: bei feinerem Zeittakt der Quelle (MP4, 1/90000) liegt der gerundete Wert bis 0,5 ms
        // daneben - mindestens so viel Spielraum (bis 1.3.2 schlug die Pruefung dann falsch an)
        return abs(zs - q.sekunden) <= max(q.takt / 2, 0.0005)
    }

    /// Zeitstempel des ersten Pakets einer Spur (ffprobe). Scheitert ffprobe, ist das ein Fehler (bis 1.2.1 wurde er
    /// verschluckt und "" verglichen); eine leere Ausgabe ist gueltig (Spur ohne Paket im gelesenen Bereich).
    func erstesPaket(_ datei: String, _ spec: String) throws -> String {
        let r = try lauf(["ffprobe", "-v", "error", "-select_streams", spec, "-read_intervals", "%+#1", "-show_entries",
                          "packet=pts_time", "-of", "csv=p=0", datei])
        let z = r.ausgabe.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? ""
        return z.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init) ?? ""
    }

    // --- Teil 2 ---------------------------------------------------------------------------------------------------

    /// Teil 2 (Hardware-Strang): Abschnittszahl (Tempo-Messung, falls noetig) + Entrauschen/Kodieren; danach video.mov weg
    public func kodierePhase(_ w: Arbeit) throws {
        do { try kodierePhaseInnen(w) } catch { throw protokolliere(error) }
    }

    func kodierePhaseInnen(_ w: Arbeit) throws {
        guard let f = fakten, let p = plan else { throw VTFehler("erst analysieren", art: .intern) }
        w.weiter()
        defer { w.pauseSeit = Date() }
        if w.kodiert { return }
        let a = optionen
        let T = w.T
        // Reste eines abgebrochenen Versuchs weg (Abschnittsdateien, Messung, Tempo-Probe) - video.mov bleibt
        for n in (try? FileManager.default.contentsOfDirectory(atPath: w.tmp)) ?? []
        where (n.hasPrefix("enc") && n.hasSuffix(".mov")) || n.hasPrefix("messung") || n.hasPrefix("tempo") {
            try? FileManager.default.removeItem(atPath: T(n))
        }
        let fpsWert = Bruch(f.fps)?.wert ?? 24
        // App: Abschnittszahl dieses Macs (einmal gemessen, je Chip + macOS gemerkt); Messfehler -> Standard
        var segmente = max(1, a.segmente)
        if a.segmenteAuto {
            if let t = Tempospeicher.geltend() {
                segmente = t.abschnitte
                if case .gemessenAm(let d) = t.herkunft { log("    Abschnitte: \(segmente) (gemessen am \(Tempospeicher.datumText(d)))") }
                else { log("    Abschnitte: \(segmente) (Tempo-Liste fuer \(Tempospeicher.chip))") }
                protokoll.melde(.abschnitte(segmente, t.herkunft))
            } else if p.staerke == 0 {
                segmente = SEGMENTE   // ohne Filter nicht messen: die Probe wuerde das reine Encoder-Tempo merken
                log("    Abschnitte: \(SEGMENTE) (ohne Entrauschen nicht gemessen)")
                protokoll.melde(.abschnitte(segmente, .standard))
            } else {
                do { segmente = try messeTempo(f, p, T) } catch {
                    try Abbruch.aktuell.pruefe()
                    log("    Tempo-Messung fehlgeschlagen (\(error)) -> \(SEGMENTE) Abschnitte, nichts gespeichert")
                    segmente = SEGMENTE
                    protokoll.melde(.abschnitte(segmente, .standard))
                }
            }
        }

        // 3) Entrauschen + Kodieren (Hardware)
        log("3/6 Entrauschen + Kodieren (Apple-Hardware) ...")
        try schritt(.kodieren)
        let t = Date()
        var cmd = vtencBasis(f, p, T, aus: T("enc.mov"), segmente: segmente) + ["--fortschritt", "1", "--zeiten", T("zeiten.txt")]
        if f.videoStart > 0 { cmd += ["--versatz", String(format: "%.6f", f.videoStart)] }
        if let m = f.mastering { cmd += ["--master", m.vt] }
        if let c = f.cll { cmd += ["--cll", "\(c.0),\(c.1)"] }
        if p.dvErzeugen != nil { cmd += ["--messen", T("messung")] }
        if Testschalter.einmal("ABBRUCH_VOR_VTENC") { Abbruch.aktuell.abbrechen() }   // Test: Abbrechen genau vor dem Start von vtenc
        let waechter = PlatzWaechter(pfad: a.tempBasis, abbruch: Abbruch.aktuell, knapp: platzKnapp)
        waechter.start()
        let (rc, aus, meldungen): (Int32, String, String)
        do {
            defer { waechter.stop() }   // auch nach einem Fehler (bis 1.3.2 lief er weiter und konnte spaeter den Abschluss abbrechen)
            (rc, aus, meldungen) = try laufVtenc(["/usr/bin/nice", "-n", "10"] + cmd)
        }
        if waechter.ausgeloest {
            for z in aus.split(separator: "\n") where z.hasPrefix("DATEI ") { try? FileManager.default.removeItem(atPath: String(z.dropFirst(6))) }
            throw VTFehler("zu wenig Platz in \(a.tempBasis): unter \(Platz.gb(Platz.boden)) frei - Kodieren abgebrochen, bevor das Laufwerk voll ist",
                           anzeige: "Zu wenig Platz: unter \(groesseText(Platz.boden)) frei – Kodieren abgebrochen, bevor das Laufwerk voll ist", art: .platzMac)
        }
        let zeilen = aus.split(separator: "\n").map(String.init)
        let erg = zeilen.first { $0.hasPrefix("ERGEBNIS") } ?? ""
        let teile = zeilen.filter { $0.hasPrefix("DATEI ") }.map { String($0.dropFirst(6)) }
        let messdateien = zeilen.filter { $0.hasPrefix("MESSDATEI ") }.map { String($0.dropFirst(10)) }
        try Abbruch.aktuell.pruefe()
        if rc != 0 || erg.isEmpty || teile.isEmpty {
            throw VTFehler("vtenc fehlgeschlagen (Fehlercode \(rc))", art: .programm, programm: "vtenc", details: meldungen)
        }
        w.teile = teile; w.messdateien = messdateien
        var werte: [String: String] = [:]
        for x in erg.split(separator: " ").dropFirst() {
            let kv = x.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { werte[kv[0]] = kv[1] }
        }
        let bilder = Int(werte["bilder"] ?? "0") ?? 0
        w.bilder = bilder
        log("    \(bilder) Bilder in \(f0(Date().timeIntervalSince(t))) s (\(werte["fps"] ?? "?") fps, \(werte["segmente"] ?? "1") Abschnitt(e))")
        if (Int(werte["breite"] ?? "") ?? 0, Int(werte["hoehe"] ?? "") ?? 0) != (p.zielW, p.zielH) {
            throw VTFehler("kodierte Bildgroesse \(werte["breite"] ?? "")x\(werte["hoehe"] ?? "") statt \(p.zielW)x\(p.zielH)", art: .pruefung)
        }
        // Liegt jedes Bild auf dem gleichmaessigen Raster der Bildrate (hoechstens ein halbes Bild daneben)? Sonst bekommt die Ausgabe die
        // echten Zeitpunkte der Quelle: schwankende Bildrate, Video beginnt nach dem Ton. Bis 1.4.4 verglich die App nur Anfang und Ende -
        // eine MP4 mit schwankender Bildrate lief dadurch ohne Meldung neben dem Ton (gemessen 0,8 s nach 7 s).
        guard let abw = Double(werte["abweichung"] ?? "") else { throw VTFehler("vtenc ohne Zeitangaben", art: .intern) }
        w.zeiten = abw > 0.5 / fpsWert || f.videoStart > 0 ? T("zeiten.txt") : nil
        if f.videoStart > 0 { log(String(format: "    Video beginnt %.3f s nach dem Anfang der Datei - bleibt so", f.videoStart)) }
        if abw > 0.5 / fpsWert { log(String(format: "    Bilder nicht im gleichmaessigen Abstand (bis %.3f s) - die Zeitpunkte der Quelle werden uebernommen", abw)) }
        try? FileManager.default.removeItem(atPath: T("video.mov"))
        w.kodiert = true
    }

    // --- Teil 3 ---------------------------------------------------------------------------------------------------

    /// Teil 3 (Neben-Strang): DV erzeugen, einsetzen, zusammensetzen, pruefen, verschieben. Jeder Schritt laesst seine
    /// Eingabe stehen, bis seine Ausgabe vollstaendig ist -> nach einem Fehler setzt ein neuer Aufruf beim ersten offenen
    /// Schritt fort (Fortsetzen).
    public func abschliessen(_ w: Arbeit) throws -> Ergebnis {
        do { return try abschliessenInnen(w) } catch { w.pauseSeit = Date(); throw protokolliere(error) }
    }

    func abschliessenInnen(_ w: Arbeit) throws -> Ergebnis {
        guard let f = fakten, let p = plan else { throw VTFehler("erst analysieren", art: .intern) }
        let a = optionen, ziel = p.ziel, tStart = w.start
        w.weiter()
        let T = w.T
        let bilder = w.bilder
        // Platz fuer den Zusammenbau: Kodat + Tonspuren zusaetzlich (Spitze 2 x Kodat + 2 x Tonspuren) - nur solange die
        // Abschnitte noch nicht zusammengehaengt sind
        if w.hevc == nil && !w.zusammengesetzt {
            let kodatBytes = w.teile.reduce(Int64(0)) { $0 + Platz.groesse($1) }, tonBytes = Platz.groesse(T("aux.mka"))
            let freiZ = Platz.frei(a.tempBasis) - platzVorbehalt()
            if freiZ < kodatBytes + tonBytes + Platz.boden {
                throw VTFehler(String(format: "zu wenig Platz fuer den Zusammenbau in %@: %.0f GB frei, gebraucht ~%.0f GB", a.tempBasis,
                                      Double(freiZ) / 1e9, Double(kodatBytes + tonBytes + Platz.boden) / 1e9),
                               anzeige: "Zu wenig Platz für den Zusammenbau: \(groesseText(freiZ)) frei, gebraucht etwa \(groesseText(kodatBytes + tonBytes + Platz.boden))",
                               art: .platzMac)
            }
        }
        if let art = p.dvErzeugen, let m = f.mastering, !w.dvFertig {
            log("    Dolby Vision erzeugen ...")
            try schritt(.dvErzeugen)
            var h10: [(Int, Int)]? = nil
            if art == .hdr10plus {
                var grund: String?
                if let hp = w.hdr10p { (h10, grund) = try hdr10plusSzenen(hp, bilder) } else { grund = "HDR10+ nicht auslesbar" }
                if let g = grund { log("    HINWEIS: \(g) - Dolby Vision nur aus eigener Messung") }
            }
            let (r, _, text) = try erzeugeRPU(try leseMessung(w.messdateien, bilder), m, f.cll, h10, fps: Bruch(f.fps)?.wert ?? 24, T)
            w.rpu = r; w.rpuBilder = bilder
            log("    " + text)
            w.dvFertig = true
        }
        if w.rpu != nil && w.rpuBilder != bilder {
            throw VTFehler("RPU hat \(w.rpuBilder) Bilder, Video \(bilder) - Dolby Vision waere verschoben", art: .pruefung)
        }

        if !w.zusammengesetzt {
            // 4) Dynamische Metadaten wieder einsetzen
            if w.hevc == nil || (w.rpu != nil && !w.dvEingesetzt) || (w.hdr10p != nil && !w.h10Eingesetzt) {
                log("4/6 Dolby Vision / HDR10+ einsetzen ...")
                try schritt(.einsetzen)
            }
            if w.hevc == nil {
                // Abschnitte aneinanderhaengen (jeder beginnt mit IDR-Bild + Parametersaetzen). Die Abschnitte bleiben, bis
                // enc.hevc vollstaendig ist (bis 1.2.1 wurden sie dabei schon geloescht - ein Fehler hier kostete das Kodieren).
                // Die Platzspitze steigt dadurch nicht ueber die beim Zusammensetzen (2 x Kodat + Ton).
                FileManager.default.createFile(atPath: T("enc.hevc"), contents: nil)
                guard let ausDatei = FileHandle(forWritingAtPath: T("enc.hevc")) else { throw VTFehler("enc.hevc nicht anlegbar", art: .intern) }
                do {
                    for teil in w.teile {
                        let pr = Process()
                        pr.executableURL = try Werkzeuge.url("ffmpeg")
                        pr.arguments = ["-v", "error", "-nostdin", "-i", teil, "-map", "0:v:0", "-c:v", "copy", "-bsf:v", "hevc_mp4toannexb", "-f", "hevc", "-"]
                        pr.environment = Werkzeuge.umgebung
                        let ep = Pipe()
                        pr.standardOutput = ausDatei; pr.standardError = ep; pr.standardInput = FileHandle.nullDevice
                        try pr.run()
                        Abbruch.aktuell.an(pr)
                        let ed = ep.fileHandleForReading.readDataToEndOfFile()
                        pr.waitUntilExit()
                        Abbruch.aktuell.ab(pr)
                        try Abbruch.aktuell.pruefe()
                        if pr.terminationStatus != 0 {
                            throw VTFehler("Abschnitt \((teil as NSString).lastPathComponent) nicht lesbar (Fehlercode \(pr.terminationStatus))", art: .programm,
                                           programm: "ffmpeg", details: ende(String(decoding: ed, as: UTF8.self), 1500))
                        }
                    }
                    try ausDatei.close()
                } catch { try? ausDatei.close(); throw error }
                for teil in w.teile { try? FileManager.default.removeItem(atPath: teil) }
                w.hevc = T("enc.hevc")
            }
            if let r = w.rpu, !w.dvEingesetzt {
                try lauf(["dovi_tool", "inject-rpu", "-i", w.hevc!, "--rpu-in", r, "-o", T("dv.hevc")])
                try? FileManager.default.removeItem(atPath: w.hevc!); w.hevc = T("dv.hevc"); w.dvEingesetzt = true
            }
            if let hp = w.hdr10p, !w.h10Eingesetzt {
                try lauf(["hdr10plus_tool", "inject", "-i", w.hevc!, "-j", hp, "-o", T("hdr10p.hevc")])
                try? FileManager.default.removeItem(atPath: w.hevc!); w.hevc = T("hdr10p.hevc"); w.h10Eingesetzt = true
            }
            try Abbruch.aktuell.pruefe()

            // 5) Muxen: Video + Ton + Untertitel + Kapitel
            log("5/6 MKV zusammensetzen ...")
            try schritt(.zusammensetzen)
            let (pc, tc, mc) = f.sdr.map { ($0.primaries, 1, $0.matrix) } ?? f.farbe.mkvCodes
            var vid = (w.zeiten.map { ["--timestamps", "0:\($0)"] } ?? ["--default-duration", "0:\(f.fps)fps"]) + ["--color-primaries", "0:\(pc)", "--color-transfer-characteristics", "0:\(tc)",
                       "--color-matrix-coefficients", "0:\(mc)", "--color-range", "0:1", "--color-bits-per-channel", "0:10",
                       "--chroma-siting", "0:1,\(f.v.s("chroma_location") == "left" ? 2 : 1)"]
            if f.bildpunkt != nil { let (aw, ah) = f.anzeige(p.zielW, p.zielH); vid += ["--display-dimensions", "0:\(aw)x\(ah)"] }
            if let m = f.mastering {
                vid += ["--chromaticity-coordinates", "0:" + m.mkvChroma, "--white-color-coordinates", "0:" + m.mkvWeiss,
                        "--max-luminance", "0:" + m.max, "--min-luminance", "0:" + m.min]
            }
            if let c = f.cll { vid += ["--max-content-light", "0:\(c.0)", "--max-frame-light", "0:\(c.1)"] }
            let aux = try jsonObjekt(try lauf(["mkvmerge", "-J", T("aux.mka")]).daten)
            let auxIDs = aux.a("tracks").map { $0.i("id") }
            let soll1 = p.ton.count + p.untertitel.count
            if auxIDs.count != soll1 { throw VTFehler("aux.mka hat \(auxIDs.count) Spuren statt \(soll1)", art: .pruefung) }
            // Schriften einer ASS-Untertitelspur gehen mit (bis 1.4.4 fielen sie weg, der Untertitel sah dann anders aus)
            var srcopt = ["--no-video"] + (p.untertitel.contains { $0.istASS } ? [] : ["--no-attachments"])
            for (k, i) in auxIDs.prefix(p.ton.count).enumerated() {
                srcopt += ["--default-track-flag", "\(i):\(k == 0 ? 1 : 0)", "--forced-display-flag", "\(i):0",
                           "--language", "\(i):\(p.ton[k].sprache)", "--track-name", "\(i):\(p.ton[k].name)"]
            }
            // hoechstens ein erzwungener Untertitel ist Standard: er laeuft von selbst mit, volle Untertitel schaltet man ein
            let standard = p.untertitel.firstIndex { p.optionUntertitelErzwungen || $0.istErzwungen }
            for (k, i) in auxIDs.dropFirst(p.ton.count).enumerated() {
                let u = p.untertitel[k], erzwungen = p.optionUntertitelErzwungen || u.istErzwungen
                srcopt += ["--default-track-flag", "\(i):\(k == standard ? 1 : 0)", "--forced-display-flag", "\(i):\(erzwungen ? 1 : 0)",
                           "--language", "\(i):\(u.sprache)", "--track-name", "\(i):\(u.name)"]
            }
            let order = ["0:0"] + auxIDs.map { "1:\($0)" }
            let titel = f.mkv.o("container").o("properties").s("title")
            // Standard-Kapitelliste aus Schritt 1 (MKV-Quelle); sonst bringt aux.mka die Kapitel mit (andere Formate, Zwischenstand von 1.4.0)
            let kapitel = FileManager.default.fileExists(atPath: T("kapitel.xml")) ? ["--chapters", T("kapitel.xml")] : []
            let cmd5 = ["mkvmerge", "-o", T("final.mkv")] + (titel.map { ["--title", $0] } ?? []) + kapitel + vid + [w.hevc!] + srcopt + [T("aux.mka"),
                        "--track-order", order.joined(separator: ",")]
            let r5 = try lauf(cmd5, pruefen: false)
            if r5.status != 0 && r5.status != 1 {   // 1 = nur Warnungen
                try Abbruch.aktuell.pruefe()
                throw VTFehler("mkvmerge fehlgeschlagen (Fehlercode \(r5.status))", art: .programm, programm: "mkvmerge", details: ende(r5.ausgabe, 1500))
            }
            try? FileManager.default.removeItem(atPath: w.hevc!); w.hevc = nil
            w.zusammengesetzt = true
            try Abbruch.aktuell.pruefe()
        }

        // 6) Pruefen
        if !w.geprueft {
            log("6/6 Pruefen ...")
            try schritt(.pruefen)
            try pruefeAusgabe(f, p, w)
            w.geprueft = true
        }

        // Ergebnis ans Ziel verschieben (Kopie in Stuecken mit Fortschritt; bleibt das Schreiben stehen -> haengt)
        log("Verschiebe ans Ziel ...")
        try schritt(.verschieben)
        let g1 = try verschiebeAnsZiel(T("final.mkv"), ziel, w)
        let dauer = Date().timeIntervalSince(tStart) - w.wartezeit
        log(String(format: "FERTIG: %@ (%.1f GB) in %d min %02d s", ziel, Double(g1) / 1e9, Int(dauer / 60), Int(dauer.truncatingRemainder(dividingBy: 60))))
        return Ergebnis(ziel: ziel, bytes: g1, sekunden: dauer)
    }

    /// Schritt 6: Ausgabe gegen Plan und Quelle pruefen (Quell-Zeitstempel stammen vom Einlesen - kein Zugriff auf die Quelle)
    func pruefeAusgabe(_ f: Fakten, _ p: Plan, _ w: Arbeit) throws {
        let T = w.T, bilder = w.bilder
        let out = try jsonObjekt(try lauf(["mkvmerge", "-J", T("final.mkv")]).daten)
        let ov = out.a("tracks").filter { $0.s("type") == "video" }
        let oa = out.a("tracks").filter { $0.s("type") == "audio" }
        let os_ = out.a("tracks").filter { $0.s("type") == "subtitles" }
        if ov.count != 1 || !(ov[0].s("codec") ?? "").contains("HEVC") { throw VTFehler("Ausgabe: Videospur fehlt/falsch", art: .pruefung) }
        if ov[0].o("properties").s("pixel_dimensions") != "\(p.zielW)x\(p.zielH)" {
            throw VTFehler("Ausgabe: Bildgroesse \(ov[0].o("properties").s("pixel_dimensions") ?? "None") statt \(p.zielW)x\(p.zielH)", art: .pruefung)
        }
        let (aw, ah) = f.anzeige(p.zielW, p.zielH)
        if f.bildpunkt != nil && ov[0].o("properties").s("display_dimensions") != "\(aw)x\(ah)" {
            throw VTFehler("Ausgabe: Anzeigegroesse \(ov[0].o("properties").s("display_dimensions") ?? "None") statt \(aw)x\(ah)", art: .pruefung)
        }
        // Codec-Kennung vergleichen; nur Matroska hat eine - bei MP4 liefert mkvmerge keine, dann der Codec-Name (bis 1.4.1 scheiterte so
        // jede MP4 nach dem Kodieren, gemessen 21.12.)
        let tonGleich = oa.count == p.ton.count && zip(oa, p.ton).allSatisfy { z, q in
            q.codecID.isEmpty ? z.s("codec") == q.codec : z.o("properties").s("codec_id") == q.codecID
        }
        if !tonGleich {
            throw VTFehler("Ausgabe: Tonspuren weichen ab (\(oa.map { $0.s("codec") ?? "?" }.joined(separator: ", ")) statt "
                           + "\(p.ton.map { $0.codec }.joined(separator: ", ")))", art: .pruefung)
        }
        if os_.count != p.untertitel.count { throw VTFehler("Ausgabe: Untertitel weichen ab", art: .pruefung) }
        let np = try lauf(["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_packets", "-show_entries",
                           "stream=nb_read_packets", "-of", "csv=p=0", T("final.mkv")]).ausgabe
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").first.map(String.init) ?? ""
        if Int(np) != bilder { throw VTFehler("Ausgabe hat \(np) Bilder statt \(bilder)", art: .pruefung) }
        if let z = w.zeiten {   // ungleichmaessige Bildrate: jeder Zeitpunkt muss stimmen (MKV rundet auf Millisekunden)
            let soll = try String(contentsOfFile: z, encoding: .utf8).split(separator: "\n").dropFirst().compactMap { Double($0) }
            let ist = try lauf(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time", "-of", "csv=p=0", T("final.mkv")]).ausgabe
                .split(whereSeparator: { $0 == "\n" || $0 == "," }).compactMap { Double($0) }.sorted()
            if ist.count != soll.count || zip(ist, soll).contains(where: { abs($0 * 1000 - $1) > 1.1 }) {
                throw VTFehler("Zeitpunkte der Bilder weichen von der Quelle ab - Bild und Ton liefen auseinander", art: .pruefung)
            }
        }
        // Zeitstempel von Ton/Untertitel: erstes Paket je Spur muss in Quelle (beim Einlesen gemessen) und Ausgabe gleich sein
        for (k, s) in p.ton.enumerated() {
            let qv = w.quellPTS[s.id], zv = try erstesPaket(T("final.mkv"), "a:\(k)")
            if !gleicherZeitpunkt(qv, zv) { throw VTFehler("Ton \(k + 1): erstes Paket bei \(zv) s statt \(qv?.text ?? "") s - Ton waere verschoben", art: .pruefung) }
        }
        for (k, u) in p.untertitel.enumerated() {
            let qv = w.quellPTS[u.id], zv = try erstesPaket(T("final.mkv"), "s:\(k)")
            if !gleicherZeitpunkt(qv, zv) { throw VTFehler("Untertitel \(k + 1): erstes Paket bei \(zv) s statt \(qv?.text ?? "") s", art: .pruefung) }
        }
        let kz = out.a("chapters").reduce(0) { $0 + $1.i("num_entries") }
        if FileManager.default.fileExists(atPath: T("kapitel.xml")) {
            // Standard-Fassung: Ausgabe muss genau diese eine Liste tragen (Anfang + Name je Kapitel)
            try lauf(["mkvextract", T("final.mkv"), "chapters", T("kapitel-ausgabe.xml")])
            let soll = try kapitelListe(T("kapitel.xml")), ist = try kapitelListe(T("kapitel-ausgabe.xml"))
            if ist.fassungen != 1 || ist.kapitel != soll.kapitel {
                throw VTFehler("Kapitel: \(ist.kapitel.count) in \(ist.fassungen) Fassung(en) statt \(soll.kapitel.count) der Standard-Fassung"
                               + (ist.fassungen == 1 && ist.kapitel.count == soll.kapitel.count ? " (Zeiten/Namen weichen ab)" : ""), art: .pruefung)
            }
        } else {
            let kq = f.kapitel
            if kq != kz { throw VTFehler("Kapitel: \(kz) statt \(kq)", art: .pruefung) }
        }
        log("    Ton/Untertitel-Zeitstempel gleich, \(kz) Kapitel")
        let quellBilder = f.spuren.first { $0.typ == "video" && $0.bilder != 0 }?.bilder ?? 0
        if quellBilder != 0 && quellBilder != bilder {   // Statistik-Tag; bei abgeschnittenen Samples falsch -> nur Hinweis
            log("    HINWEIS: Quelle meldet laut Statistik \(quellBilder) Bilder, gelesen/kodiert \(bilder)")
        }
        if let r = w.rpu {
            let (_, rb) = try rohr(annexB(T("final.mkv")), ["dovi_tool", "extract-rpu", "-", "-o", T("rpu-check.bin")], T("rpu-check"))
            let soll = try sha256(r)
            if rb != 0 || (try? sha256(T("rpu-check.bin"))) != soll { throw VTFehler("Dolby-Vision-RPU in der Ausgabe weicht ab", art: .pruefung) }
            log("    Dolby Vision: RPU bytegenau, \(bilder) Bilder")
        }
        if let hp = w.hdr10p {
            // Pruefsumme statt beide JSON-Dateien ganz in den Speicher zu laden (bei langen Filmen Hunderte MB je Datei): dasselbe
            // Programm liest dieselben Daten -> dieselbe Datei
            let tool = ["hdr10plus_tool"] + (w.hdr10pOhnePruefung ? ["--skip-validation"] : []) + ["extract", "-o", T("hdr10p-check.json"), "-"]
            let (_, rb) = try rohr(annexB(T("final.mkv")), tool, T("hdr10p-check"))
            let soll = try sha256(hp)
            if rb != 0 || (try? sha256(T("hdr10p-check.json"))) != soll { throw VTFehler("HDR10+-Daten in der Ausgabe weichen ab", art: .pruefung) }
            log("    HDR10+: identisch")
        }
        let fo = try jsonObjekt(try lauf(["ffprobe", "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1", "-show_frames",
                                          "-show_entries", "frame=side_data_list", "-show_streams", "-of", "json", T("final.mkv")]).daten)
        let st0 = fo.a("streams").first ?? [:]
        let osd = (fo.a("frames").first ?? [:]).a("side_data_list") + st0.a("side_data_list")
        let (m2, c2) = hdr10Werte(osd)
        if let m = f.mastering, m2?.vt != m.vt { throw VTFehler("HDR10-Werte in der Ausgabe weichen ab", art: .pruefung) }
        if let c = f.cll, c2 == nil || c2! != c { throw VTFehler("HDR10-Werte in der Ausgabe weichen ab", art: .pruefung) }
        if w.rpu != nil && dvInfo(osd).0 != 8 { throw VTFehler("Ausgabe meldet kein Dolby Vision Profil 8", art: .pruefung) }
        let sollTrc = f.farbe.transfer
        if st0.s("color_transfer") != sollTrc || !["yuv420p10le", "p010le"].contains(st0.s("pix_fmt") ?? "") {
            throw VTFehler("Ausgabe: Farbe/Bittiefe \(st0.s("color_transfer") ?? "None")/\(st0.s("pix_fmt") ?? "None") statt \(sollTrc)/10 bit", art: .pruefung)
        }
        if let c = f.sdr, st0.s("color_space") != c.matrixName {
            throw VTFehler("Ausgabe: Farbmatrix \(st0.s("color_space") ?? "None") statt \(c.matrixName)", art: .pruefung)
        }
        let hdrText = (f.mastering != nil || f.cll != nil) ? "HDR10-Werte gleich"
            : (f.farbeText.split(separator: ",").first.map(String.init) ?? f.farbeText) + ", 10 bit richtig gekennzeichnet"
        log("    Bilder \(bilder), Ton \(oa.count) Spur(en), Untertitel \(os_.count), \(hdrText)")
    }

    /// Fertige Datei ans Ziel - EINE Funktion fuer den normalen Ablauf und fuer "Fortsetzen" einer fertigen Datei (bis 1.3.0
    /// zweimal vorhanden, die zweite mit eigener 60-s-Grenze). Vorab: Ziel erreichbar, beschreibbar, FAT32, Platz, Zieldatei
    /// schon da. Kopie in eine eigene .part-Datei (je Versuch ein Name), dann umbenennen. Eine vorhandene Zieldatei wird nur mit
    /// `ersetzen` ersetzt ("Ersetzen" in der App); sonst verweigert macOS das Umbenennen selbst (moveItem, keine Luecke zwischen
    /// Pruefen und Schreiben) -> zielVorhanden, die App fragt. Bis 1.3.0 wurde sie hier ohne Rueckfrage geloescht (gefunden 11.12.).
    /// Keine eigene Zeitgrenze; Abbrechen beendet das Warten sofort.
    /// `altePart`/`partMerken`: siehe Kodierer.altePart - nur genau die gemerkte .part-Datei dieses Films wird geloescht.
    public static func insZiel(_ von: String, _ ziel: String, ersetzen: Bool, altePart: String? = nil, partMerken: ((String?) -> Void)? = nil,
                               fortschritt: @escaping (Double) -> Void) throws -> Int64 {
        let abgebrochen = VTFehler("abgebrochen", art: .abgebrochen)
        let ordner = (ziel as NSString).deletingLastPathComponent
        let bytes = Platz.groesse(von)   // lokale Datei
        if testHaengen("zielpruefung") {   // Testschalter: die Zielpruefung haengt (Test "Abbrechen wartet nicht")
            _ = warteAuf(Abbruch.aktuell, { () -> Bool in while true { sleep(3600) } })
            throw abgebrochen
        }
        if let zp = try ZielProblem.pruefe(ordner: ordner, bytes: bytes) {
            switch zp {
            case .nichtErreichbar: throw VTFehler("Zielordner nicht erreichbar", art: .nichtErreichbar)
            case .schreibgeschuetzt: throw VTFehler("Zielordner schreibgeschuetzt", art: .zielUngeeignet)
            case .zuGrossFuerFat32:
                var f = VTFehler("Datei zu gross fuer das Dateisystem des Ziels (FAT32: hoechstens 4 GB)", art: .zielUngeeignet); f.fat32 = true
                throw f
            case .voll(let frei, let braucht): throw VTFehler("Ziel voll: \(Platz.gb(frei)) frei, gebraucht \(Platz.gb(braucht))", art: .zielVoll)
            }
        }
        let zielVorhanden = VTFehler("Ziel existiert schon: " + ziel, anzeige: "Das Ziel gibt es schon: \(ziel)", art: .zielVorhanden)
        if !ersetzen {   // vor dem Kopieren fragen, nicht erst nach Minuten Kopierzeit
            guard let da = warteAuf(Abbruch.aktuell, { FileManager.default.fileExists(atPath: ziel) }) else { throw abgebrochen }
            if da { throw zielVorhanden }
        }
        if let alt = altePart, alt != ziel {
            guard warteAuf(Abbruch.aktuell, { () -> Bool in try? FileManager.default.removeItem(atPath: alt); return true }) != nil else { throw abgebrochen }
        }
        let part = (ordner as NSString).appendingPathComponent(Platz.passenderName((ziel as NSString).lastPathComponent, ".vt-" + String(UUID().uuidString.prefix(8)) + ".part", bytes: 250))
        partMerken?(part)
        do {
            try kopiereUeberwacht(von, part, fortschritt: fortschritt)
            guard let g1 = warteAuf(Abbruch.aktuell, { Platz.groesse(part) }) else { throw abgebrochen }
            if g1 != bytes { throw VTFehler("Kopie unvollstaendig (\(g1) statt \(bytes) Bytes)", art: .nichtErreichbar) }
            let fehler: Error?? = warteAuf { () -> Error? in
                do {
                    // Ersetzen: die alte Datei erst beiseite, dann die neue an ihren Platz, dann die alte weg. Scheitert das Umbenennen, kommt
                    // die alte zurueck (bis 1.4.4 war sie dann schon geloescht).
                    var alt: String?
                    if ersetzen && FileManager.default.fileExists(atPath: ziel) {
                        let a = part + ".alt"
                        try FileManager.default.moveItem(atPath: ziel, toPath: a); alt = a
                    }
                    do { try FileManager.default.moveItem(atPath: part, toPath: ziel) } catch {
                        if let a = alt { try? FileManager.default.moveItem(atPath: a, toPath: ziel) }
                        throw error
                    }
                    if let a = alt { try? FileManager.default.removeItem(atPath: a) }
                    return nil
                } catch { return error }
            }
            guard let f = fehler else { throw abgebrochen }
            if let f = f { throw schreibArt(f) == .zielVorhanden ? zielVorhanden : schreibFehler(f) }
            partMerken?(nil)
            return g1
        } catch {
            // .part im Hintergrund wegraeumen - auf einem haengenden Speicher wuerde das selbst haengen
            DispatchQueue.global().async { try? FileManager.default.removeItem(atPath: part) }
            throw error
        }
    }

    /// Verschieben im normalen Ablauf. Scheitert es (auch "Zieldatei gibt es schon"), kommt die fertige, gepruefte Datei in den
    /// Ordner "RefineOwl" (Filme-Ordner) und geht nicht verloren; die App setzt von dort fort.
    /// Auch beim Abbrechen (Liste abbrechen, App beenden) kommt der fertige Film dorthin (bis 1.3.2 wurde er mit
    /// den Zwischendateien geloescht) - der Fehler bleibt dann "abgebrochen".
    func verschiebeAnsZiel(_ von: String, _ ziel: String, _ w: Arbeit) throws -> Int64 {
        do {
            return try Kodierer.insZiel(von, ziel, ersetzen: optionen.zielErsetzen, altePart: altePart, partMerken: partMerken) {
                self.protokoll.melde(.fortschritt(.verschieben, $0))
            }
        } catch {
            let f = VTFehler.aus(error)
            let ablage = Platz.nichtVerschoben
            try? FileManager.default.createDirectory(atPath: ablage, withIntermediateDirectories: true)
            let dort = Platz.freierName(ablage, (ziel as NSString).lastPathComponent)
            if (try? FileManager.default.moveItem(atPath: von, toPath: dort)) != nil {
                w.lokal = dort
                if f.art == .abgebrochen || Abbruch.aktuell.abgebrochen {
                    log("Abgebrochen beim Verschieben - der fertige, gepruefte Film liegt in " + dort)
                    var g = VTFehler("abgebrochen", art: .abgebrochen); g.schritt = .verschieben
                    throw g
                }
                var g = VTFehler("Verschieben ans Ziel fehlgeschlagen: \(f.text) - die fertige Datei liegt in \(dort)", anzeige: f.anzeige,
                                 art: f.art, programm: f.programm, details: f.details)
                g.schritt = .verschieben
                throw g
            }
            throw f
        }
    }

    // --- Hilfen fuer lange Laeufe (Fortschritt, Abbruch) ------------------------------------------------------------------

    nonisolated(unsafe) static var testHaengenErledigt = Set<String>()

    /// Testschalter VT_TEST_HAENGEN=einlesen|verschieben|zielpruefung: einmal je Prozess einen festhaengenden Zugriff
    /// vortaeuschen (prueft, dass "Abbrechen" nicht darauf wartet)
    static func testHaengen(_ wo: String) -> Bool {
        guard (Testschalter.wert("HAENGEN") ?? "").split(separator: ",").contains(where: { $0 == wo }) else { return false }
        Testschalter.lock.lock(); defer { Testschalter.lock.unlock() }
        return testHaengenErledigt.insert(wo).inserted
    }

    /// Programm mit Fortschrittszeilen auf stdout (Einlesen von der Quelle). Keine eigene Zeitgrenze: gewartet wird, solange
    /// das Programm laeuft (ein langsamer Speicher ist langsam, nicht kaputt). Abbrechen beendet das Warten sofort,
    /// auch wenn das Programm an einem haengenden Speicher festsitzt. Scheitert es, entscheidet die Fehlerausgabe (Tabelle
    /// Speicherfehler), ob es ein Speicherfehler ist; ihr Rest wird nach Programmende noch gelesen (die letzte Zeile ist die von
    /// macOS - bis 1.3.0 konnte sie verloren gehen).
    /// Liefert die Fehlerausgabe des Programms (Hinweise wie "File ended prematurely" bei Fehlercode 0).
    @discardableResult
    func laufMitFortschritt(_ args: [String], testHaengen wo: String? = nil, zeile: @escaping (String) -> Void) throws -> String {
        let name = (args[0] as NSString).lastPathComponent
        let abbruch = Abbruch.aktuell
        try abbruch.pruefe()
        let pr = Process()
        pr.executableURL = try Werkzeuge.url(args[0]); pr.arguments = Array(args.dropFirst()); pr.environment = Werkzeuge.umgebung
        let o = Pipe(), e = Pipe()
        pr.standardOutput = o; pr.standardError = e; pr.standardInput = FileHandle.nullDevice
        var puffer = Data(), fehler = Data(), testGestoppt = false
        let lock = NSLock()
        let haengenTesten = wo.map { Kodierer.testHaengen($0) } ?? false
        o.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock()
            if d.isEmpty { lock.unlock(); return }
            if haengenTesten && !testGestoppt { testGestoppt = true; kill(pr.processIdentifier, SIGSTOP) }   // Test: Programm einfrieren
            puffer.append(d)
            while let nl = puffer.firstIndex(of: 0x0A) {
                let z = String(decoding: puffer[puffer.startIndex..<nl], as: UTF8.self)
                puffer.removeSubrange(puffer.startIndex...nl)
                zeile(z)
            }
            lock.unlock()
        }
        e.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); fehler.append(d); if fehler.count > 65536 { fehler = fehler.suffix(32768) }; lock.unlock()
        }
        let fertig = DispatchSemaphore(value: 0)
        pr.terminationHandler = { _ in fertig.signal() }
        try pr.run()
        abbruch.an(pr)
        defer { abbruch.ab(pr) }
        while fertig.wait(timeout: .now() + 0.2) == .timedOut {   // 0,2 s: nur wie oft nach "Abbrechen" geschaut wird
            if abbruch.abgebrochen {
                o.fileHandleForReading.readabilityHandler = nil
                e.fileHandleForReading.readabilityHandler = nil
                throw VTFehler("abgebrochen", art: .abgebrochen)
            }
        }
        o.fileHandleForReading.readabilityHandler = nil
        e.fileHandleForReading.readabilityHandler = nil
        let rest = (try? e.fileHandleForReading.readToEnd()) ?? Data()   // Programm ist beendet: Rest der Fehlerausgabe nachlesen
        lock.lock(); fehler.append(rest); let fehlerText = String(decoding: fehler, as: UTF8.self); lock.unlock()
        try abbruch.pruefe()
        // Speicherfehler auch bei Fehlercode 0: ffmpeg beendet sich nach einem Lesefehler mitten im Film ("Error during demuxing:
        // Input/output error") mit 0 und hinterlaesst eine abgeschnittene Kopie (gemessen 11.12., Laufwerk beim Einlesen abgezogen)
        if let art = Speicherfehler.art(text: fehlerText) {
            throw VTFehler("\(name): Quelle nicht vollstaendig lesbar", art: art, programm: name,
                           details: ende(fehlerText.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
        }
        if pr.terminationStatus != 0 {
            throw VTFehler("\(name) fehlgeschlagen (Fehlercode \(pr.terminationStatus))", art: .programm,
                           programm: name, details: ende(fehlerText.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
        }
        return fehlerText
    }

    /// vtenc: stdout sammeln (ERGEBNIS/DATEI/MESSDATEI); FORTSCHRITT-Zeilen werden Ereignisse; FEHLER-/Hinweis-Zeilen kommen
    /// ins Protokoll, die letzten Meldungen (ohne laufende Bildzaehler) gehen als Details an einen Fehler.
    func laufVtenc(_ args: [String]) throws -> (Int32, String, String) {
        let pr = Process()
        pr.executableURL = URL(fileURLWithPath: args[0]); pr.arguments = Array(args.dropFirst()); pr.environment = Werkzeuge.umgebung
        let o = Pipe(), e = Pipe()
        pr.standardOutput = o; pr.standardError = e; pr.standardInput = FileHandle.nullDevice
        var puffer = Data(), meldungen: [String] = []
        let lock = NSLock()
        e.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); puffer.append(d)
            while let nl = puffer.firstIndex(of: 0x0A) {
                let z = String(decoding: puffer[puffer.startIndex..<nl], as: UTF8.self)
                puffer.removeSubrange(puffer.startIndex...nl)
                if z.hasPrefix("FORTSCHRITT ") {
                    let t = z.split(separator: " ")
                    if t.count >= 4, let b = Int(t[1]), let g = Int(t[2]), let fps = Double(t[3]) {
                        self.protokoll.melde(.kodieren(bilder: b, gesamt: g, fps: fps))
                        if g > 0 { self.protokoll.melde(.fortschritt(.kodieren, Double(b) / Double(g))) }
                    }
                } else if !z.hasPrefix("  Bild ") {
                    meldungen.append(z); if meldungen.count > 40 { meldungen.removeFirst() }
                    if z.hasPrefix("FEHLER") || z.hasPrefix("Hinweis") { self.protokoll.log("    vtenc: " + z) }
                }
            }
            lock.unlock()
        }
        // wie lauf(): nach Abbrechen startet nichts mehr; angemeldet erst nach dem Start (an() beendet ein Programm, das nach dem
        // Abbrechen noch anlief - bis 1.3.2 meldete es sich vor run() an und lief dann den ganzen Film durch)
        try Abbruch.aktuell.pruefe()
        try pr.run()
        Abbruch.aktuell.an(pr)
        let od = (try? o.fileHandleForReading.readToEnd()) ?? Data()
        pr.waitUntilExit()
        e.fileHandleForReading.readabilityHandler = nil
        Abbruch.aktuell.ab(pr)
        lock.lock(); let m = meldungen.joined(separator: "\n"); lock.unlock()
        return (pr.terminationStatus, String(decoding: od, as: UTF8.self), m)
    }

    /// Kopie in einem eigenen Faden. Keine eigene Zeitgrenze: gewartet wird, solange macOS schreibt. Abbrechen beendet das
    /// Warten sofort, auch wenn das Schreiben gerade haengt; der Faden hoert beim naechsten Stueck auf und raeumt seine eigene
    /// .part-Datei weg.
    public static func kopiereUeberwacht(_ von: String, _ nach: String, fortschritt: @escaping (Double) -> Void) throws {
        let lock = NSLock()
        var ergebnis: Result<Void, Error>?, weiter = true
        let fertig = DispatchSemaphore(value: 0)
        let abbruch = Abbruch.aktuell
        let haengenTesten = testHaengen("verschieben")
        let t = Thread {
            let r = Result<Void, Error> {
                try kopiereDatei(von, nach, weiter: { lock.lock(); defer { lock.unlock() }; return weiter }) { a in
                    fortschritt(a)
                    if haengenTesten { while true { lock.lock(); let w = weiter; lock.unlock(); if !w { break }; usleep(200_000) } }  // Test: Schreiben haengt
                }
            }
            if case .failure = r { try? FileManager.default.removeItem(atPath: nach) }
            lock.lock(); ergebnis = r; lock.unlock()
            fertig.signal()
        }
        t.start()
        while fertig.wait(timeout: .now() + 0.2) == .timedOut {   // 0,2 s: nur wie oft nach "Abbrechen" geschaut wird
            if abbruch.abgebrochen { lock.lock(); weiter = false; lock.unlock(); throw VTFehler("abgebrochen", art: .abgebrochen) }
        }
        lock.lock(); let r = ergebnis!; lock.unlock()
        try r.get()
    }

    /// Datei in 16-MB-Stuecken kopieren (Fortschritt, Abbruch). Schreibfehler werden nach Art gemeldet (Ziel voll,
    /// schreibgeschuetzt, Datei zu gross fuer FAT32, sonst nicht erreichbar); ein Autorelease-Pool je Stueck haelt den
    /// Speicher flach.
    public static func kopiereDatei(_ von: String, _ nach: String, weiter: () -> Bool = { true }, fortschritt: (Double) -> Void) throws {
        guard let ein = FileHandle(forReadingAtPath: von) else { throw VTFehler("nicht lesbar: \(von)", art: .intern) }
        do { try Data().write(to: URL(fileURLWithPath: nach)) } catch { try? ein.close(); throw schreibFehler(error) }
        guard let aus = FileHandle(forWritingAtPath: nach) else { try? ein.close(); throw VTFehler("Ziel nicht beschreibbar: \(nach)", art: .zielUngeeignet) }
        defer { try? ein.close(); try? aus.close() }
        let gesamt = Double(((try? FileManager.default.attributesOfItem(atPath: von)[.size]) as? NSNumber)?.int64Value ?? 1)
        var kopiert = 0.0, fertig = false
        while !fertig {
            try Abbruch.aktuell.pruefe()
            if !weiter() { throw VTFehler("abgebrochen", art: .abgebrochen) }
            try autoreleasepool {
                guard let d = try ein.read(upToCount: 16 << 20), !d.isEmpty else { fertig = true; return }
                do { try aus.write(contentsOf: d) } catch { throw schreibFehler(error) }
                kopiert += Double(d.count)
            }
            fortschritt(min(0.99, kopiert / gesamt))   // fertig erst, wenn alles auf dem Ziel gesichert ist
        }
        do { try aus.synchronize() } catch { throw schreibFehler(error) }
        fortschritt(1)
    }

    /// POSIX-Fehlercode eines Schreibfehlers (direkt oder als Unterfehler)
    static func posixCode(_ e: Error) -> Int32? {
        let ns = e as NSError
        if ns.domain == NSPOSIXErrorDomain { return Int32(ns.code) }
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain { return Int32(u.code) }
        return nil
    }

    /// Art eines Schreib-/Verschiebefehlers aus dem Fehlercode von macOS. Speicherfehler ueber dieselbe Tabelle wie bei den
    /// Programmen (Speicherfehler); ein unbekannter Fehler ist "unerwartet" (bis 1.3.0 hiess er "nicht erreichbar" und eine
    /// Nachfrage mit 5-s-Grenze korrigierte das - die Nachfrage gibt es nicht mehr).
    static func schreibArt(_ e: Error) -> FehlerArt {
        let ns = e as NSError, c = posixCode(e)
        if c == EEXIST || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteFileExistsError) { return .zielVorhanden }
        if c == ENOSPC || c == EDQUOT || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError) { return .zielVoll }
        if c == EFBIG || c == EROFS || c == EACCES || c == EPERM
            || (ns.domain == NSCocoaErrorDomain && [NSFileWriteVolumeReadOnlyError, NSFileWriteNoPermissionError].contains(ns.code)) { return .zielUngeeignet }
        if let c = c, let art = Speicherfehler.art(code: c) { return art }
        return .intern
    }

    /// Schreibfehler als VTFehler (Text, Art, FAT32-Kennung) - eine Stelle statt vier
    static func schreibFehler(_ e: Error) -> VTFehler {
        var f = VTFehler(schreibText(e), art: schreibArt(e)); f.fat32 = posixCode(e) == EFBIG
        return f
    }

    static func schreibText(_ e: Error) -> String {
        let c = posixCode(e)
        if c == EFBIG { return "Datei zu gross fuer das Dateisystem des Ziels (FAT32: hoechstens 4 GB)" }
        return "Schreiben ans Ziel fehlgeschlagen: \(e.localizedDescription)" + (c.map { " (errno \($0))" } ?? "")
    }
}
