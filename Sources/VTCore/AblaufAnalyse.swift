// Analyse der Quelle und Entscheidungen fuer den Lauf (Protokoll bis "Ziel:").
import Foundation

extension Kodierer {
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
        let codec = v.s("codec_name") ?? ""
        let bits = try Kodierer.bittiefe(v)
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
        let farbe = try Kodierer.farbeDerQuelle(kurve: trc, primaer: prim, profil5: dvp == 5)
        let ist601 = farbe == .sdr && SDRFarbe(prim: prim, matrix: v.s("color_space") ?? "", w: w, h: h).ist601
        let farbeText = (ist601 ? "SDR (BT.601)" : farbe.name) + (bits == 8 ? ", 8 bit" : "")
        let st = Double(v.s("start_time") ?? "0") ?? 0
        // spaeter Beginn (Video nach dem Ton) geht seit 1.5.0 ueber die Zeitstempel der Bilder. Beginnt die ganze Datei spaeter als bei 0
        // (gesehen: UHD-Remux, Bild und Ton bei 0,017 s; Fernsehmitschnitt), faellt dieser gemeinsame Vorlauf weg (Fakten.vorlauf).
        if st < -0.001 { throw VTFehler("Video beginnt nicht bei 0 (\(v.s("start_time") ?? "") s) - Ton/Bild wuerde verschoben", anzeige: "Das Video beginnt nicht bei 0 – Ton und Bild würden verschoben", art: .quelleUngeeignet) }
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
        if !nurMessen { logDolbyVision(f, a) }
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
        logBalken(f, pb.zuschnitt.map { _ in (pb.zielW, pb.zielH) })
        let p = try planen(f, a)
        logPlan(p)
        log("Ziel: " + p.ziel)
        plan = p
        return (f, p)
    }

    /// 8 und 10 bit, HEVC und H.264; Ausgabe immer HEVC Main10. Alles andere lehnt die App ab.
    static func bittiefe(_ v: JSON) throws -> Int {
        let codec = v.s("codec_name") ?? "", pix = v.s("pix_fmt") ?? ""
        if !["hevc", "h264"].contains(codec) || !["yuv420p10le", "p010le", "yuv420p", "yuvj420p"].contains(pix) {
            throw VTFehler("nur HEVC/H.264 in 4:2:0 mit 8 oder 10 bit (Quelle: \(v.s("codec_name") ?? "None") \(v.s("pix_fmt") ?? "None"))",
                           anzeige: "Videoformat nicht unterstützt (\(v.s("codec_name") ?? "?") \(v.s("pix_fmt") ?? "?")) – nur HEVC oder H.264 mit 8 oder 10 Bit", art: .quelleUngeeignet)
        }
        if let fo = v.s("field_order"), ["tt", "bb", "tb", "bt"].contains(fo) {
            throw VTFehler("Zeilensprung-Video (interlaced, \(fo)) wird nicht unterstuetzt", anzeige: "Zeilensprung-Video (interlaced) wird nicht unterstützt", art: .quelleUngeeignet)
        }
        return ["yuv420p10le", "p010le"].contains(pix) ? 10 : 8
    }

    static func farbeDerQuelle(kurve trc: String, primaer prim: String, profil5: Bool) throws -> Farbe {
        let farbe: Farbe
        if profil5 || trc == "smpte2084" { farbe = .pq }
        else if trc == "arib-std-b67" { farbe = .hlg }
        else if ["unknown", "bt709", "smpte170m", "bt470bg", "gamma22", "gamma28", "iec61966-2-1"].contains(trc)
                    && ["unknown", "bt709", "smpte170m", "bt470bg", "smpte240m"].contains(prim) { farbe = .sdr }
        else { throw VTFehler("unbekannte Farbangabe der Quelle (\(prim)/\(trc))", anzeige: "Unbekannte Farbangabe der Quelle (\(prim)/\(trc))", art: .quelleUngeeignet) }
        if farbe != .sdr && prim != "bt2020" && !profil5 {
            throw VTFehler("HDR ohne BT.2020-Farbraum (\(prim)/\(trc)) wird nicht unterstuetzt", anzeige: "HDR ohne BT.2020-Farbraum wird nicht unterstützt", art: .quelleUngeeignet)
        }
        return farbe
    }

    func logDolbyVision(_ f: Fakten, _ a: Optionen) {
        let dvE = dvEntscheidung(f, a)
        if f.dvProfil == 0 && f.farbe == .pq {
            if dvE.1 { log("Dolby Vision: wird NICHT erzeugt - die Quelle hat keine Mastering-Werte (HDR10)") }
            else if dvE.0 == .hdr10plus { log("Dolby Vision: wird aus HDR10+ und eigener Messung erzeugt (Profil 8.1)") }
            else if dvE.0 == .messung { log("Dolby Vision: wird aus eigener Messung erzeugt (Profil 8.1, --dv)") }
            else { log("Dolby Vision: keins (mit --dv aus eigener Messung erzeugen)") }
        } else if a.dv {
            log("--dv ohne Wirkung: " + (f.dvProfil != 0 ? "die Quelle hat schon Dolby Vision" : "nur fuer HDR10-Filme"))
        }
    }

    /// `ziel`: Bildgroesse nach dem Schneiden (nil = Balken bleiben)
    func logBalken(_ f: Fakten, _ ziel: (Int, Int)?) {
        let (ob, un, li, re) = (f.balken.oben, f.balken.unten, f.balken.links, f.balken.rechts)
        if !f.balken.nennenswert {
            log("Balken: keine (\(f.balkenStellen) Stellen)")
        } else if let (zw, zh) = ziel {
            log("Balken: oben \(ob), unten \(un), links \(li), rechts \(re) px (\(f.balkenStellen) Stellen) - werden weggeschnitten -> \(zw)x\(zh)")
        } else {
            log("Balken: oben \(ob), unten \(un), links \(li), rechts \(re) px (\(f.balkenStellen) Stellen) - bleiben (--kein-zuschnitt)")
        }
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
}
