// Quelle einlesen (mkvmerge + ffprobe), Spurwahl, HDR10-Werte, Dolby-Vision-Kennung.
import Foundation

public struct Spur: Sendable {
    public let id: Int
    public let typ: String          // video | audio | subtitles
    public let codec: String
    public let codecID: String
    public let sprache: String
    public let spracheIETF: String
    public let kanaele: Int
    public let standard: Bool
    public let erzwungen: Bool
    public let name: String
    public let profil: String
    public let bitrate: Int
    public let bilder: Int
    /// die Datei kennzeichnet die Spur selbst als Kommentar oder Audiodeskription (Matroska FlagCommentary/FlagVisualImpaired)
    public let kommentar: Bool
    /// Text-Untertitel einer MP4 (tx3g/mov_text; mkvmerge nennt keine Kennung): Matroska kennt das Format nicht -> beim Einlesen SRT
    public var mp4Text: Bool { typ == "subtitles" && codecID.isEmpty && codec == "Timed Text" }
    /// Sprache mit zwei Buchstaben ("de"), "" = unbekannt
    public var code: String { sprachCode(sprache, spracheIETF) }
    /// von der Datei als erzwungen gekennzeichnet (Kennzeichen oder Name)
    public var istErzwungen: Bool { erzwungen || name.lowercased().contains("forced") || name.lowercased().contains("erzwungen") }
    public var istText: Bool { ["S_TEXT/UTF8", "S_TEXT/ASCII"].contains(codecID) || mp4Text }
    public var istASS: Bool { ["S_TEXT/ASS", "S_TEXT/SSA"].contains(codecID) }
    public init(id: Int, typ: String, codec: String, codecID: String, sprache: String, spracheIETF: String, kanaele: Int, standard: Bool,
                erzwungen: Bool, name: String, profil: String, bitrate: Int, bilder: Int, kommentar: Bool = false) {
        self.id = id; self.typ = typ; self.codec = codec; self.codecID = codecID; self.sprache = sprache; self.spracheIETF = spracheIETF
        self.kanaele = kanaele; self.standard = standard; self.erzwungen = erzwungen; self.name = name; self.profil = profil
        self.bitrate = bitrate; self.bilder = bilder; self.kommentar = kommentar
    }
}

public struct QuellDaten {
    public let mkv: JSON
    public let v: JSON              // ffprobe-Videostrom
    public let sd: [JSON]           // Nebendaten des ersten Bilds + des Stroms
    public let spuren: [Spur]
    public let dauer: Double        // Sekunden (ffprobe format)
    public let bytes: Int64         // Dateigroesse (ffprobe format) - keine eigene Groessenabfrage mehr
    public let startZeit: Double    // Startzeit der Datei (ffprobe format), fuer die Pruefwerte aus dem Einlesen
    /// ffprobe scheiterte an der Datei, die Angaben stammen aus dem 2-s-Ausschnitt (Fehlermeldung von ffprobe fuers Protokoll)
    public let ersatzweg: String?
}

/// Darf die App die Datei lesen? macOS verweigert das bei fehlenden Dateirechten (EACCES) und bei geschuetzten Ordnern ohne Freigabe
/// (EPERM: Schreibtisch, Dokumente, Downloads, Wechselmedien, Netzlaufwerke). Bis 1.4.4 hiess das "mkvmerge ist abgebrochen".
func leserechtPruefen(_ src: String) throws {
    let code: Int32? = warteAuf { let d = open(src, O_RDONLY | O_CLOEXEC); if d >= 0 { close(d); return 0 }; return errno }
    guard let c = code else { throw VTFehler("abgebrochen", art: .abgebrochen) }
    if c == EACCES || c == EPERM { throw VTFehler("keine Leserechte (\(String(cString: strerror(c)))): " + src, art: .keinZugriff) }
}

/// Quelle lesen: 3 Programmaufrufe (mkvmerge, ffprobe Stroeme + Format, ffprobe erstes Bild); `schritt` meldet jeden
/// erledigten Aufruf (Fortschritt der Analyse).
/// Ersatzweg: ffprobe gibt die GANZE Datei auf, wenn sich ein Decoder nicht oeffnen laesst (defekte
/// VobSub-Spur, Bildgroesse 0x0); -sn hilft nicht. Nur dann kopiert mkvmerge die ersten 2 s ohne Untertitel nach `zwischen`
/// (etwa 20 MB), ffprobe liest Video und Ton daraus. Untertitel, Dauer, Bitrate und Bildzahl kommen aus mkvmerge -J, die
/// Groesse von macOS. Die App benutzt die Untertitel, an denen ffprobe scheitert, nie (nur Text und PGS).
func leseQuelle(_ src: String, zwischen: String, schritt: (Int) -> Void = { _ in }) throws -> QuellDaten {
    try leserechtPruefen(src)
    let mkv = try jsonObjekt(try lauf(["mkvmerge", "-J", src], speicher: true).daten)
    schritt(1)
    if !mkv.o("container").b("recognized") {
        throw VTFehler("keine lesbare Filmdatei (mkvmerge erkennt das Format nicht)", anzeige: "Das ist keine lesbare Filmdatei", art: .quelleUngeeignet)
    }
    var probeZiel = src, ersatz: String?, ersatzGrund: String?
    defer { if let e = ersatz { try? FileManager.default.removeItem(atPath: e) } }
    let ff: JSON
    do {
        ff = try jsonObjekt(try lauf(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", src], speicher: true).daten)
    } catch let f as VTFehler where f.art == .programm {
        try FileManager.default.createDirectory(atPath: zwischen, withIntermediateDirectories: true)
        let kopf = (zwischen as NSString).appendingPathComponent("analyse-" + String(UUID().uuidString.prefix(8)) + ".mkv")
        ersatz = kopf
        // mkvmerge: Fehlercode 1 = nur Warnungen (Datei geschrieben), 2 = Fehler
        let k = try lauf(["mkvmerge", "-q", "-o", kopf, "--no-subtitles", "--split", "parts:00:00:00-00:00:02", src], pruefen: false, speicher: true)
        if k.status > 1 {
            throw VTFehler("ffprobe und Ersatzweg (mkvmerge-Ausschnitt) gescheitert", art: .programm, programm: "ffprobe",
                           details: f.details.map { ende($0 + "\n" + k.fehlerText + k.ausgabe, 1500) })
        }
        ff = try jsonObjekt(try lauf(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", kopf]).daten)
        probeZiel = kopf
        // Grund = letzte Meldungszeile von ffprobe (ohne die angefangene JSON-Ausgabe "{" auf stdout)
        ersatzGrund = (f.details ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !"{}[]\"".contains($0.first!) } ?? f.text
    }
    schritt(2)
    let fr = try jsonObjekt(try lauf(["ffprobe", "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1",
                                      "-show_frames", "-show_entries", "frame=side_data_list", "-of", "json", probeZiel], speicher: ersatz == nil).daten)
    schritt(3)
    // Stroeme des Ausschnitts haben neue Nummern (Untertitel fehlen): k-ter Strom = k-te Spur ohne Untertitel
    var ffs: [Int: JSON] = [:]
    if ersatz == nil {
        for s in ff.a("streams") { ffs[s.i("index")] = s }
    } else {
        let ohneUT = mkv.a("tracks").filter { $0.s("type") != "subtitles" }.map { $0.i("id") }
        for s in ff.a("streams") where s.i("index") < ohneUT.count { ffs[ohneUT[s.i("index")]] = s }
    }
    var spuren: [Spur] = []
    for t in mkv.a("tracks") {
        let p = t.o("properties")
        let s = ffs[t.i("id")] ?? [:]
        let typ = t.s("type") ?? ""
        if !s.isEmpty {
            let ct = s.s("codec_type")
            if ct != typ && ct != (typ == "subtitles" ? "subtitle" : nil) {
                throw VTFehler("Spur-Zuordnung mkvmerge/ffprobe passt nicht (Spur \(t.i("id")))", art: .intern)
            }
        }
        // Statistik der Spur (BPS, Bildzahl): im Ersatzweg die der Quelle aus mkvmerge -J, nicht die des Ausschnitts
        let bps = ersatz == nil ? s.o("tags").i("BPS") : p.i("tag_bps")
        let bilder = ersatz == nil ? s.o("tags").i("NUMBER_OF_FRAMES") : p.i("tag_number_of_frames")
        let kan = p.i("audio_channels") != 0 ? p.i("audio_channels") : s.i("channels")
        let br = s.i("bit_rate") != 0 ? s.i("bit_rate") : bps
        spuren.append(Spur(id: t.i("id"), typ: typ, codec: t.s("codec") ?? "", codecID: p.s("codec_id") ?? "",
                           sprache: (p.s("language").flatMap { $0.isEmpty ? nil : $0 } ?? "und").lowercased(),
                           spracheIETF: (p.s("language_ietf") ?? "").lowercased(),
                           kanaele: kan, standard: p.b("default_track"), erzwungen: p.b("forced_track") || s.o("disposition").i("forced") == 1,   // MP4: nur ffprobe nennt es
                           name: p.s("track_name") ?? "", profil: s.s("profile") ?? "",
                           bitrate: br, bilder: bilder, kommentar: p.b("flag_commentary") || p.b("flag_visual_impaired")))
    }
    let video = ff.a("streams").filter { $0.s("codec_type") == "video" && !$0.o("disposition").b("attached_pic") }
    guard let v = video.first else { throw VTFehler("keine Videospur", anzeige: "Keine Videospur gefunden", art: .quelleUngeeignet) }
    let sd = (fr.a("frames").first ?? [:]).a("side_data_list") + v.a("side_data_list")
    let fmt = ff.o("format")
    var dauer = Double(fmt.s("duration") ?? "0") ?? 0, bytes = Int64(fmt.s("size") ?? "0") ?? 0
    if ersatz != nil {
        dauer = Double(mkv.o("container").o("properties").i("duration")) / 1e9   // Nanosekunden
        let groesse: Int64?? = warteAuf { (try? FileManager.default.attributesOfItem(atPath: src)[.size] as? NSNumber)?.int64Value }
        guard let g = groesse else { throw VTFehler("abgebrochen", art: .abgebrochen) }
        guard let gr = g else { throw VTFehler("Groesse der Quelle nicht lesbar: " + src, art: .nichtErreichbar) }
        bytes = gr
    }
    // Startzeit der Datei: im Ersatzweg aus mkvmerge (kleinster minimum_timestamp aller Spuren, auch der Untertitel, die im
    // Ausschnitt fehlen) - gemessen an zwei Filmen: ffprobe 0,000 = mkvmerge 0,0; Ausschnitt 0,000 = mkvmerge 0,0
    var startZeit = Double(fmt.s("start_time") ?? "0") ?? 0
    if ersatz != nil {
        let ts = mkv.a("tracks").compactMap { t -> Double? in t.o("properties")["minimum_timestamp"] != nil ? Double(t.o("properties").i("minimum_timestamp")) / 1e9 : nil }
        if let m = ts.min() { startZeit = m }
    }
    return QuellDaten(mkv: mkv, v: v, sd: sd, spuren: spuren, dauer: dauer, bytes: bytes, startZeit: startZeit, ersatzweg: ersatzGrund)
}

/// Bildrate als Bruch: die Rate, die die Datei angibt, wenn der Durchschnitt dazu passt (der Durchschnitt einer MP4 liegt durch die Dauer
/// des letzten Bilds etwas daneben), sonst der Durchschnitt (schwankende Bildrate, Halbbild-Angaben).
func bildrate(_ v: JSON) -> String {
    let schnitt = v.s("avg_frame_rate") ?? "", angabe = v.s("r_frame_rate") ?? ""
    guard let s = Bruch.wert(schnitt), s > 0, s.isFinite else { return angabe }
    guard let a = Bruch.wert(angabe), a > 0, a.isFinite else { return schnitt }
    return abs(s / a - 1) < 0.002 ? angabe : schnitt
}

/// Seitenverhaeltnis der Bildpunkte (H, V), nil = quadratisch oder unbekannt. DVD-Material speichert z. B. 720x576 fuer ein 16:9-Bild
/// (64:45); bis 1.4.4 ging die Angabe verloren und der Film kam gestaucht heraus.
func bildpunktAus(_ v: JSON) -> (Int, Int)? {
    let t = (v.s("sample_aspect_ratio") ?? "").split(separator: ":").compactMap { Int($0) }
    guard t.count == 2, t[0] > 0, t[1] > 0, t[0] != t[1] else { return nil }
    return (t[0], t[1])
}

/// Anzahl der Teilschritte der Analyse (fuer den Fortschrittsbalken): Quelle lesen, Balkensuche (nur bei Filmen ueber 10 s),
/// Rauschmessung (nur bei Stufe auto), Vorschaubild (nur in der App). Berechnet statt fest eingetragen.
public func analyseTeilschritte(dauer: Double?, rauschen: Bool, vorschau: Bool) -> Int {
    3 + ((dauer ?? 11) > 10 ? MESSSTELLEN : 0) + (rauschen ? MESSSTELLEN : 0) + (vorschau ? 1 : 0)
}

// --- Spurwahl -------------------------------------------------------------------------------------------------------

/// Was mit dem Ton passiert (Preset)
public enum TonWahl: String, Codable, CaseIterable, Sendable { case bestePlus51, beste, alle }
/// Was mit den Untertiteln passiert (Preset)
public enum UntertitelWahl: String, Codable, CaseIterable, Sendable { case erzwungen, alle, keine }

/// Sprachcode einer Spur mit zwei Buchstaben ("de"), "" = unbekannt. Matroska nennt die Sprache nach ISO 639-2 (deu oder ger) und
/// neuere Dateien zusaetzlich nach IETF (de-AT). Verwandte Codes zaehlen zusammen: Schweizerdeutsch zu Deutsch, Bokmal und
/// Nynorsk zu Norwegisch, Mandarin und Kantonesisch zu Chinesisch.
public func sprachCode(_ sprache: String, _ ietf: String = "") -> String {
    let i = ietf.split(separator: "-").first.map(String.init) ?? ""
    let roh = i.isEmpty || i == "und" ? sprache : i
    let c = SPRACHEN_639_2B[roh] ?? (roh.count == 3 ? Locale.LanguageCode(roh).identifier(.alpha2) ?? roh : roh)
    switch c {
    case "und", "mul", "zxx", "mis", "qaa": return ""
    case "gsw": return "de"
    case "nb", "nn": return "no"
    case "cmn", "yue": return "zh"
    default: return c
    }
}
/// die Codes aus ISO 639-2, die von den ueblichen (639-3) abweichen
let SPRACHEN_639_2B = ["ger": "de", "fre": "fr", "dut": "nl", "gre": "el", "cze": "cs", "rum": "ro", "slo": "sk", "chi": "zh", "alb": "sq", "arm": "hy",
                       "baq": "eu", "bur": "my", "geo": "ka", "ice": "is", "mac": "mk", "mao": "mi", "may": "ms", "per": "fa", "tib": "bo", "wel": "cy"]

let VERLUSTFREI: Set<String> = ["truehd_atmos", "dtshd_ma", "truehd", "flac", "pcm"]
let FORMAT_RANG: [String: Double] = ["truehd_atmos": 90, "dtshd_ma": 80, "truehd": 75, "flac": 74, "pcm": 73, "eac3_atmos": 60,
                                     "dtshd_hra": 55, "dts": 50, "eac3": 45, "ac3": 40, "aac": 30, "opus": 30]

func audioFormat(_ s: Spur) -> String {
    let c = s.codec.lowercased(), prof = s.profil.lowercased()
    if c.contains("truehd") { return c.contains("atmos") || prof.contains("atmos") ? "truehd_atmos" : "truehd" }
    if c.contains("master audio") || prof.contains("dts-hd ma") { return "dtshd_ma" }
    if c.contains("high resolution") || prof.contains("dts-hd hra") { return "dtshd_hra" }
    if c.contains("dts") { return "dts" }
    if c.contains("e-ac-3") || c.contains("eac3") { return prof.contains("atmos") ? "eac3_atmos" : "eac3" }
    if c.contains("ac-3") { return "ac3" }
    if c.contains("flac") { return "flac" }
    if c.contains("pcm") { return "pcm" }
    if c.contains("aac") { return "aac" }
    if c.contains("opus") { return "opus" }
    return "sonst"
}

/// max() mit Schluessel-Liste: lexikografisch, bei Gleichstand das erste Element
func groesster<T>(_ xs: [T], _ schluessel: (T) -> [Double]) -> T? {
    var best: T?, bk: [Double] = []
    for x in xs {
        let k = schluessel(x)
        if best == nil || bk.lexicographicallyPrecedes(k) { best = x; bk = k }   // nur echt groesser ersetzt
    }
    return best
}

/// Tonspuren nach Sprache und Wahl. `sprachen` in der gewuenschten Reihenfolge; die erste, in der es Ton gibt, gilt. Kommentar- und
/// Audiodeskriptionsspuren (von der Datei so gekennzeichnet) werden nie gewaehlt. Leer = keine passende Spur.
func waehleTon(_ spuren: [Spur], sprachen: [String], wahl: TonWahl, sonstStandard: Bool) -> [Spur] {
    let ton = spuren.filter { $0.typ == "audio" && !$0.kommentar }
    var gruppe = sprachen.lazy.map { c in ton.filter { $0.code == c } }.first { !$0.isEmpty } ?? []
    if gruppe.isEmpty && sonstStandard, let s = ton.first(where: { $0.standard }) ?? ton.first { gruppe = ton.filter { $0.code == s.code } }
    if gruppe.isEmpty { return [] }
    func guete(_ s: Spur) -> [Double] {
        let f = audioFormat(s)
        return [FORMAT_RANG[f] ?? 10, VERLUSTFREI.contains(f) ? 0 : Double(s.bitrate)]
    }
    let ton1 = groesster(gruppe) { [Double($0.kanaele)] + guete($0) + [$0.standard ? 1 : 0, Double(-$0.id)] }!
    switch wahl {
    case .beste: return [ton1]
    case .alle:   // die beste zuerst, dann alle weiteren in den gewuenschten Sprachen, je Sprache in der Reihenfolge der Datei
        let codes = [ton1.code] + sprachen.filter { $0 != ton1.code }
        return [ton1] + codes.flatMap { c in ton.filter { $0.code == c && $0.id != ton1.id } }
    case .bestePlus51:
        let kand = ton1.kanaele == 6 ? [] : gruppe.filter { $0.kanaele == 6 && $0.id != ton1.id }
        // Gleichstand -> die Spur direkt hinter Ton 1 (meist dieselbe Fassung), dann Standard-Markierung
        func naehe(_ s: Spur) -> Double { s.id > ton1.id ? Double(-(s.id - ton1.id)) : Double(-1000 - (ton1.id - s.id)) }
        return [ton1] + (groesster(kand) { guete($0) + [naehe($0), $0.standard ? 1 : 0] }.map { [$0] } ?? [])
    }
}

/// Untertitel nach Wahl: erzwungene in der Sprache des Tons (hoechstens einer, nur gekennzeichnete - nie geraten), alle in den
/// gewuenschten Sprachen oder keine. `defekt`: ffprobe scheiterte an der Datei (defekte Bild-Untertitel) - dann keine VobSub-Spuren,
/// ffmpeg gaebe sonst den ganzen Film auf. Liefert auch einen Hinweis fuers Protokoll.
func waehleUntertitel(_ spuren: [Spur], tonSprache: String, sprachen: [String], wahl: UntertitelWahl, defekt: Bool) -> ([Spur], String) {
    let alle = spuren.filter { $0.typ == "subtitles" }
    switch wahl {
    case .keine: return ([], "abgewaehlt")
    case .alle:
        let geht = { (s: Spur) in s.istText || s.istASS || s.codecID == "S_HDMV/PGS" || (s.codecID == "S_VOBSUB" && !defekt) }
        let passend = sprachen.flatMap { c in alle.filter { $0.code == c } }
        let weg = passend.filter { !geht($0) }
        return (passend.filter(geht), weg.isEmpty ? (passend.isEmpty ? "keine in den gewaehlten Sprachen" : "") : "nicht uebernommen: " + weg.map { "Spur \($0.id) (\($0.codec))" }.joined(separator: ", "))
    case .erzwungen:
        let erzw = alle.filter { $0.code == tonSprache && $0.istErzwungen }
        if let t = erzw.first(where: { $0.istText }) ?? erzw.first(where: { $0.istASS }) { return ([t], "") }
        if let b = erzw.first(where: { $0.codecID == "S_HDMV/PGS" }) { return ([b], "nur als Bild-Untertitel (PGS) vorhanden") }
        if let x = erzw.first { return ([], "erzwungene nur als \(x.codec) vorhanden - wird nicht uebernommen") }
        return ([], "keine erzwungenen in der Sprache des Tons")
    }
}

public func spurText(_ s: Spur?) -> String {
    guard let s = s else { return "-" }
    let extra = s.typ == "audio" ? ", \(s.kanaele) Kanaele" : ""
    let br = (s.bitrate != 0 && s.typ == "audio") ? ", \(s.bitrate / 1000) kbit/s" : ""
    var codec = s.codec
    if s.typ == "subtitles" {   // SRT in MKV = Text in UTF-8 (S_TEXT/UTF8)
        codec = ["S_TEXT/UTF8": "Text UTF-8 (SRT)", "S_TEXT/ASCII": "Text ASCII", "S_TEXT/ASS": "Text UTF-8 (ASS)",
                 "S_HDMV/PGS": "Bild (PGS)"][s.codecID] ?? codec
    }
    return "Spur \(s.id): \(codec)\(extra)\(br), \(s.sprache)\(s.standard ? ", Standard" : "")\(s.erzwungen ? ", erzwungen" : "") \"\(s.name)\""
}

// --- Anzeige in der Systemsprache (App); das Protokoll behaelt spurText ---------------

/// Sprachname der Spur (ISO 639-2 aus MKV) in der Sprache des Systems
public func sprachName(_ s: String) -> String {
    let iso1 = sprachCode(s.lowercased())
    if iso1.isEmpty { return String(localized: "unbekannt") }
    return Locale.current.localizedString(forLanguageCode: iso1).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? s
}

public func kanalText(_ k: Int) -> String {
    switch k {
    case 8: return "7.1"
    case 7: return "6.1"
    case 6: return "5.1"
    case 2: return String(localized: "Stereo")
    case 1: return String(localized: "Mono")
    default: return String(localized: "\(k) Kanäle")
    }
}

public func tonName(_ s: Spur) -> String {
    let c = s.codec.replacingOccurrences(of: " Master Audio", with: " MA")
    return "\(sprachName(s.sprache)) \(c) \(kanalText(s.kanaele))"
}

/// Eine Spur als Zeile fuer Meldungen der App, z. B. "Spur 1: Russisch DTS-HD MA Stereo „Stereo“" (Anfuehrungszeichen der Region)
public func spurAnzeige(_ s: Spur) -> String {
    let name = s.name.isEmpty ? "" : " \(Locale.current.quotationBeginDelimiter ?? "\"")\(s.name)\(Locale.current.quotationEndDelimiter ?? "\"")"
    let text = tonName(s) + name
    return String(localized: "Spur \(s.id): \(text)")
}


/// Raender eines Bildes in Pixeln mit benannten Seiten. Bis 1.3.2 Zahlenreihen in zwei Reihenfolgen (Balken oben/unten/links/
/// rechts, Zuschnitt links/rechts/oben/unten) - eine Verwechslung haette still die falsche Seite abgeschnitten.
public struct Raender: Equatable, Sendable {
    public var oben, unten, links, rechts: Int
    public init(oben: Int = 0, unten: Int = 0, links: Int = 0, rechts: Int = 0) {
        self.oben = oben; self.unten = unten; self.links = links; self.rechts = rechts
    }
    /// zusammen mindestens 16 px oben+unten oder links+rechts (darunter wird nicht zugeschnitten)
    public var nennenswert: Bool { oben + unten >= 16 || links + rechts >= 16 }
    /// vtenc --crop L:R:T:B
    var vtencCrop: String { "\(links):\(rechts):\(oben):\(unten)" }
    /// Schreibweise von dovi_tool info (L5 offsets)
    var l5Text: String { "top=\(oben), bottom=\(unten), left=\(links), right=\(rechts)" }
}

// --- HDR10-Werte und Dolby-Vision-Kennung ---------------------------------------------------------------------------

public struct Mastering {
    public let vt: String          // fuer vtenc --master (ST 2086, Einheiten 0,00002 / 0,0001 cd/m2)
    public let mkvChroma: String
    public let mkvWeiss: String
    public let max: String         // nits, '.6g'
    public let min: String
}

func g6(_ x: Double) -> String { String(format: "%.6g", x) }

func hdr10Werte(_ sd: [JSON]) -> (Mastering?, (Int, Int)?) {
    let md = sd.first { ($0.s("side_data_type") ?? "").lowercased().contains("mastering display") }
    let cl = sd.first { ($0.s("side_data_type") ?? "").lowercased().contains("content light") }
    var m: Mastering?
    if let md = md, let rx = md.s("red_x"), !rx.isEmpty, let ml = md.s("max_luminance"), !ml.isEmpty {
        func F(_ k: String) -> Bruch { Bruch(md.s(k) ?? "0") ?? Bruch("0")! }
        let teile: [(String, Int64)] = [("green_x", 50000), ("green_y", 50000), ("blue_x", 50000), ("blue_y", 50000), ("red_x", 50000),
                                        ("red_y", 50000), ("white_point_x", 50000), ("white_point_y", 50000),
                                        ("max_luminance", 10000), ("min_luminance", 10000)]
        m = Mastering(vt: teile.map { String(F($0.0).gerundet(mal: $0.1)) }.joined(separator: ","),
                      mkvChroma: ["red_x", "red_y", "green_x", "green_y", "blue_x", "blue_y"].map { g6(F($0).wert) }.joined(separator: ","),
                      mkvWeiss: "\(g6(F("white_point_x").wert)),\(g6(F("white_point_y").wert))",
                      max: g6(F("max_luminance").wert), min: g6(F("min_luminance").wert))
    }
    // CLL 0/0 = "unbekannt" (CTA-861.3): mkvmerge schreibt es nicht (gemessen) -> keine Angabe
    var c: (Int, Int)?
    if let cl = cl, cl["max_content"] != nil, !(cl["max_content"] is NSNull) {
        let werte = (cl.i("max_content"), cl.i("max_average"))
        if werte != (0, 0) { c = werte }
    }
    return (m, c)
}

/// (Profil, Kompatibilitaet, EL vorhanden); -1 = Dolby Vision ohne Konfiguration, 0 = keins
func dvInfo(_ sd: [JSON]) -> (Int, Int, Int) {
    for x in sd where (x.s("side_data_type") ?? "").lowercased().contains("dovi configuration") {
        return (x.i("dv_profile"), x["dv_bl_signal_compatibility_id"] != nil ? x.i("dv_bl_signal_compatibility_id") : -1, x.i("el_present_flag"))
    }
    if sd.contains(where: { ($0.s("side_data_type") ?? "").lowercased().contains("dolby vision") }) { return (-1, -1, 0) }
    return (0, -1, 0)
}
