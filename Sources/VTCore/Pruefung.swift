// Schritt 6: die fertige Datei gegen Plan und Quelle pruefen.
import Foundation

extension Kodierer {
    /// Schritt 6: Ausgabe gegen Plan und Quelle pruefen (Quell-Zeitstempel stammen vom Einlesen - kein Zugriff auf die Quelle)
    func pruefeAusgabe(_ f: Fakten, _ p: Plan, _ w: Arbeit) throws {
        let datei = w.T("final.mkv"), bilder = w.bilder
        let out = try jsonObjekt(try lauf(["mkvmerge", "-J", datei]).daten)
        try pruefeSpuren(out, f, p)
        try pruefeZeitpunkte(datei, p, w)
        let kapitel = try pruefeKapitel(out, datei, f, w.T)
        log("    Ton/Untertitel-Zeitstempel gleich, \(kapitel) Kapitel")
        let quellBilder = f.spuren.first { $0.typ == "video" && $0.bilder != 0 }?.bilder ?? 0
        if quellBilder != 0 && quellBilder != bilder {   // Statistik-Tag; bei abgeschnittenen Samples falsch -> nur Hinweis
            log("    HINWEIS: Quelle meldet laut Statistik \(quellBilder) Bilder, gelesen/kodiert \(bilder)")
        }
        try pruefeDynamik(datei, w)
        try pruefeFarbe(datei, f, dolbyVision: w.rpu != nil)
        let hdrText = (f.mastering != nil || f.cll != nil) ? "HDR10-Werte gleich"
            : (f.farbeText.split(separator: ",").first.map(String.init) ?? f.farbeText) + ", 10 bit richtig gekennzeichnet"
        log("    Bilder \(bilder), Ton \(p.ton.count) Spur(en), Untertitel \(p.untertitel.count), \(hdrText)")
    }

    /// Spuren: Codec, Bildgroesse, Tonspuren, Untertitel
    private func pruefeSpuren(_ out: JSON, _ f: Fakten, _ p: Plan) throws {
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
    }

    /// Bildzahl, Zeitpunkte der Bilder und das erste Paket jeder Ton- und Untertitelspur
    private func pruefeZeitpunkte(_ datei: String, _ p: Plan, _ w: Arbeit) throws {
        let np = try lauf(["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_packets", "-show_entries",
                           "stream=nb_read_packets", "-of", "csv=p=0", datei]).ausgabe
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").first.map(String.init) ?? ""
        if Int(np) != w.bilder { throw VTFehler("Ausgabe hat \(np) Bilder statt \(w.bilder)", art: .pruefung) }
        if let z = w.zeiten {   // ungleichmaessige Bildrate: jeder Zeitpunkt muss stimmen (MKV rundet auf Millisekunden)
            let soll = try String(contentsOfFile: z, encoding: .utf8).split(separator: "\n").dropFirst().compactMap { Double($0) }
            let ist = try lauf(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time", "-of", "csv=p=0", datei]).ausgabe
                .split(whereSeparator: { $0 == "\n" || $0 == "," }).compactMap { Double($0) }.sorted()
            if ist.count != soll.count || zip(ist, soll).contains(where: { abs($0 * 1000 - $1) > 1.1 }) {
                throw VTFehler("Zeitpunkte der Bilder weichen von der Quelle ab - Bild und Ton liefen auseinander", art: .pruefung)
            }
        }
        // Zeitstempel von Ton/Untertitel: erstes Paket je Spur muss in Quelle (beim Einlesen gemessen) und Ausgabe gleich sein
        for (k, s) in p.ton.enumerated() {
            let qv = w.quellPTS[s.id], zv = try erstesPaket(datei, "a:\(k)")
            if !gleicherZeitpunkt(qv, zv) { throw VTFehler("Ton \(k + 1): erstes Paket bei \(zv) s statt \(qv?.text ?? "") s - Ton waere verschoben", art: .pruefung) }
        }
        for (k, u) in p.untertitel.enumerated() {
            let qv = w.quellPTS[u.id], zv = try erstesPaket(datei, "s:\(k)")
            if !gleicherZeitpunkt(qv, zv) { throw VTFehler("Untertitel \(k + 1): erstes Paket bei \(zv) s statt \(qv?.text ?? "") s", art: .pruefung) }
        }
    }

    /// liefert die Zahl der Kapitel
    private func pruefeKapitel(_ out: JSON, _ datei: String, _ f: Fakten, _ T: (String) -> String) throws -> Int {
        let kz = out.a("chapters").reduce(0) { $0 + $1.i("num_entries") }
        if FileManager.default.fileExists(atPath: T("kapitel.xml")) {
            // Standard-Fassung: Ausgabe muss genau diese eine Liste tragen (Anfang + Name je Kapitel)
            try lauf(["mkvextract", datei, "chapters", T("kapitel-ausgabe.xml")])
            let soll = try kapitelListe(T("kapitel.xml")), ist = try kapitelListe(T("kapitel-ausgabe.xml"))
            if ist.fassungen != 1 || ist.kapitel != soll.kapitel {
                throw VTFehler("Kapitel: \(ist.kapitel.count) in \(ist.fassungen) Fassung(en) statt \(soll.kapitel.count) der Standard-Fassung"
                               + (ist.fassungen == 1 && ist.kapitel.count == soll.kapitel.count ? " (Zeiten/Namen weichen ab)" : ""), art: .pruefung)
            }
        } else {
            let kq = f.kapitel
            if kq != kz { throw VTFehler("Kapitel: \(kz) statt \(kq)", art: .pruefung) }
        }
        return kz
    }

    /// Dolby Vision und HDR10+ muessen bytegenau so herauskommen, wie sie eingesetzt wurden
    private func pruefeDynamik(_ datei: String, _ w: Arbeit) throws {
        let T = w.T
        if let r = w.rpu {
            let (_, rb) = try rohr(annexB(datei), ["dovi_tool", "extract-rpu", "-", "-o", T("rpu-check.bin")], T("rpu-check"))
            let soll = try sha256(r)
            if rb != 0 || (try? sha256(T("rpu-check.bin"))) != soll { throw VTFehler("Dolby-Vision-RPU in der Ausgabe weicht ab", art: .pruefung) }
            log("    Dolby Vision: RPU bytegenau, \(w.bilder) Bilder")
        }
        if let hp = w.hdr10p {
            // Pruefsumme statt beide JSON-Dateien ganz in den Speicher zu laden (bei langen Filmen Hunderte MB je Datei): dasselbe
            // Programm liest dieselben Daten -> dieselbe Datei
            let tool = ["hdr10plus_tool"] + (w.hdr10pOhnePruefung ? ["--skip-validation"] : []) + ["extract", "-o", T("hdr10p-check.json"), "-"]
            let (_, rb) = try rohr(annexB(datei), tool, T("hdr10p-check"))
            let soll = try sha256(hp)
            if rb != 0 || (try? sha256(T("hdr10p-check.json"))) != soll { throw VTFehler("HDR10+-Daten in der Ausgabe weichen ab", art: .pruefung) }
            log("    HDR10+: identisch")
        }
    }

    /// HDR10-Werte, Dolby-Vision-Profil, Farbkennung und Bittiefe
    private func pruefeFarbe(_ datei: String, _ f: Fakten, dolbyVision: Bool) throws {
        let fo = try jsonObjekt(try lauf(["ffprobe", "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1", "-show_frames",
                                          "-show_entries", "frame=side_data_list", "-show_streams", "-of", "json", datei]).daten)
        let st0 = fo.a("streams").first ?? [:]
        let osd = (fo.a("frames").first ?? [:]).a("side_data_list") + st0.a("side_data_list")
        let (m2, c2) = hdr10Werte(osd)
        if let m = f.mastering, m2?.vt != m.vt { throw VTFehler("HDR10-Werte in der Ausgabe weichen ab", art: .pruefung) }
        if let c = f.cll, c2 == nil || c2! != c { throw VTFehler("HDR10-Werte in der Ausgabe weichen ab", art: .pruefung) }
        if dolbyVision && dvInfo(osd).0 != 8 { throw VTFehler("Ausgabe meldet kein Dolby Vision Profil 8", art: .pruefung) }
        let sollTrc = f.farbe.transfer
        if st0.s("color_transfer") != sollTrc || !["yuv420p10le", "p010le"].contains(st0.s("pix_fmt") ?? "") {
            throw VTFehler("Ausgabe: Farbe/Bittiefe \(st0.s("color_transfer") ?? "None")/\(st0.s("pix_fmt") ?? "None") statt \(sollTrc)/10 bit", art: .pruefung)
        }
        if let c = f.sdr, st0.s("color_space") != c.matrixName {
            throw VTFehler("Ausgabe: Farbmatrix \(st0.s("color_space") ?? "None") statt \(c.matrixName)", art: .pruefung)
        }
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
}
