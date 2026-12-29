// Teil 1: Platz pruefen, Quelle einlesen, Dolby Vision und HDR10+ sichern.
import Foundation

extension Kodierer {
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
            let braucht = Platz.zumEinlesen(groesse) + Platz.reserve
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

    private func vorbereitenInnen(_ f: Fakten, _ p: Plan, _ w: Arbeit) throws {
        if !w.eingelesen {
            try einlesen(f, p, w)
            w.eingelesen = true
            try Abbruch.aktuell.pruefe()
        }
        if !w.gesichert {
            // 2) Dolby Vision / HDR10+ aus der lokalen Kopie sichern
            try schritt(.sichern)
            let dv = f.dvProfil == 0 ? nil : try dolbyVisionSichern(f, p, w.T)
            if dv == nil { log("2/6 kein Dolby Vision") }
            let hdr10p = try hdr10plusSichern(f, w)
            try Abbruch.aktuell.pruefe()
            w.rpu = dv?.rpu; w.rpuBilder = dv?.bilder ?? 0; w.hdr10p = hdr10p
            w.gesichert = true
        }
    }

    private func einlesen(_ f: Fakten, _ p: Plan, _ w: Arbeit) throws {
        // 1) EIN Lesedurchgang von der Quelle: Video verlustfrei nach MOV, Ton/Untertitel/Kapitel nach aux.mka
        let T = w.T, t = Date()
        log("1/6 Video umpacken (verlustfrei, ein Lesedurchgang) ...")
        try schritt(.einlesen)
        let spuren = p.ton + p.untertitel
        if f.vorlauf > 0 { log(String(format: "    Die Datei beginnt erst bei %.3f s - alle Spuren und Kapitel ruecken gemeinsam auf 0", f.vorlauf)) }
        let befehl = try einleseBefehl(f, p, T)
        let meldungen = try laufMitFortschritt(befehl, testHaengen: "einlesen") { [protokoll] zeile in
            if zeile.hasPrefix("out_time_us="), let us = Double(zeile.dropFirst(12)), f.dauer > 0 {
                protokoll.melde(.fortschritt(.einlesen, min(1, us / 1e6 / f.dauer)))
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
        for s in spuren { pts[s.id] = try erstesPaketAusCRC(T("erst-\(s.id).crc"), startZeit: f.startZeit - f.vorlauf) }
        w.quellPTS = pts
        // Testschalter VT_TEST_TONVERSATZ_MS=n: Ton im Zwischenstand um n ms verschieben - die Pruefung muss anschlagen
        if let t = Testschalter.wert("TONVERSATZ_MS"), let ms = Int(t), !p.ton.isEmpty {
            try lauf(["mkvmerge", "-q", "-o", T("aux-versatz.mka"), "--sync", "0:\(ms)", T("aux.mka")], pruefen: false)
            try FileManager.default.removeItem(atPath: T("aux.mka"))
            try FileManager.default.moveItem(atPath: T("aux-versatz.mka"), toPath: T("aux.mka"))
            log("TEST: Ton um \(ms) ms verschoben (VT_TEST_TONVERSATZ_MS)")
        }
        log("    \(f0(Date().timeIntervalSince(t))) s")
    }

    /// ffmpeg-Aufruf fuers Einlesen: EIN Lesedurchgang fuer Video, Ton, Untertitel, Kapitel und Pruefwerte
    private func einleseBefehl(_ f: Fakten, _ p: Plan, _ T: (String) -> String) throws -> [String] {
        var cmd1 = ["ffmpeg", "-v", "error", "-nostdin", "-y", "-progress", "pipe:1", "-nostats", "-i", quelle,
                    "-map", "0:v:0", "-c", "copy", "-tag:v", f.codec == "hevc" ? "hvc1" : "avc1"]
                    + (f.videoStart > 0 ? ["-output_ts_offset", String(format: "-%.6f", f.videoStart)] : []) + [T("video.mov")]
        let spuren = p.ton + p.untertitel
        for s in spuren { cmd1 += ["-map", "0:\(s.id)"] }
        // Kapitel einer MKV: nur die Standard-Fassung, per mkvextract (liest nur das Kapitel-Element, 0,05 s bei 49 GB auf einer Netzfreigabe).
        // ffmpeg legt mehrere Fassungen (Editionen) zu einer Liste zusammen und wirft dabei fast alles aus der zweiten weg
        // (gemessen: 2 x 13 Kapitel -> 14 gemischte, die Pruefung brach ab). Darum nur die Standard-Fassung.
        let mkvKapitel = f.istMatroska && f.kapitel > 0
        if mkvKapitel { try standardKapitelSichern(quelle, T("kapitel.xml"), T("kapitel-alle.xml"), vorlauf: f.vorlauf) }
        // Text-Untertitel einer MP4 -> SRT, auch fuer den Pruefwert (MP4 beginnt mit einem leeren Text)
        let utSRT = p.untertitel.enumerated().filter { $0.element.mp4Text }.flatMap { ["-c:s:\($0.offset)", "srt"] }
        if p.untertitel.contains(where: { $0.istASS }) { cmd1 += ["-map", "0:t?"] }   // Schriften
        cmd1 += ["-c", "copy"] + utSRT + ["-map_chapters", mkvKapitel ? "-1" : "0", T("aux.mka")]
        // Pruefwerte fuer Schritt 6 im SELBEN Lesedurchgang: je Ton-/Untertitelspur das erste Paket mitschreiben (framecrc,
        // 1 Paket). Bis 1.3.0 las ein zweiter Durchgang die Quelle bis zum ersten Paket jeder Spur - bei einem spaeten
        // erzwungenen Untertitel minutenlang. Danach braucht kein Schritt mehr die Quelle.
        for s in spuren { cmd1 += ["-map", "0:\(s.id)", "-c", "copy"] + (s.mp4Text ? ["-c:s", "srt"] : []) + ["-frames", "1", "-f", "framecrc", T("erst-\(s.id).crc")] }
        return cmd1
    }

    /// Dolby-Vision-Daten der Quelle als Profil 8.1, passend zum geschnittenen Bild
    private func dolbyVisionSichern(_ f: Fakten, _ p: Plan, _ T: (String) -> String) throws -> (rpu: String, bilder: Int) {
        let dvp = f.dvProfil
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
        var rpu = T("rpu.bin")
        var info = try rpuInfo(rpu)
        // Dolby Vision ohne Kennzeichnung im Container (Profil unbekannt): Profil aus den Daten selbst. Bis 1.3.2 scheiterte so
        // ein Profil-7-Film erst nach dem Kodieren an der Pruefung ("kein Profil 8").
        if dvp == -1 {
            log("    Dolby Vision ohne Angabe im Container - Profil laut Daten: \(info.profil)")
            // Profil 5 erkennt schon die Analyse; hier hiesse es, dass der Film mittendrin wechselt
            if info.profil == 5 { throw VTFehler("Dolby Vision Profil 5 erst nach der Analyse erkannt", art: .programm, programm: "dovi_tool") }
            if info.profil == 7 { try extrahiere(profil7: true); info = try rpuInfo(rpu) }
        }
        let rpuBilder = info.bilder
        let l5 = info.l5
        if dvp == 5 {
            // Kurven je Bild fuer die Umrechnung in vtenc; die Daten selbst nach Profil 8.1 (Modus 3, Werte je Szene bleiben)
            let (n, stuecke) = try schreibeDV5(rpu, T("dv5.bin"), json: T("dv5.json"))
            if n != rpuBilder { throw VTFehler("Dolby Vision Profil 5: Kurven fuer \(n) statt \(rpuBilder) Bilder", art: .pruefung) }
            try JSONSerialization.data(withJSONObject: ["mode": 3]).write(to: URL(fileURLWithPath: T("rpu-81.json")))
            try lauf(["dovi_tool", "editor", "-i", rpu, "-j", T("rpu-81.json"), "-o", T("rpu-81.bin")])
            rpu = T("rpu-81.bin")
            info = try rpuInfo(rpu)
            if info.profil != 8 || info.bilder != rpuBilder { throw VTFehler("Dolby Vision: Umwandlung nach 8.1 ergab Profil \(info.profil), \(info.bilder) Bilder", art: .pruefung) }
            log("    Profil 5 -> 8.1, \(stuecke) verschiedene Farbkurven")
        }
        log("    RPU: \(rpuBilder) Bilder, aktiver Bereich (L5): \(l5)")
        if let z = p.zuschnitt {
            // Balken sind weg -> aktiven Bereich in der RPU auf 0 setzen (wie HandBrakes RPU-Umrechner beim Crop)
            try JSONSerialization.data(withJSONObject: ["active_area": ["crop": true]]).write(to: URL(fileURLWithPath: T("rpu-crop.json")))
            try lauf(["dovi_tool", "editor", "-i", rpu, "-j", T("rpu-crop.json"), "-o", T("rpu-c.bin")])
            rpu = T("rpu-c.bin")
            let erw = z.l5Text
            log("    RPU-Bildbereich auf 0 gesetzt" + (l5 == erw ? "" : " (HINWEIS: L5 war \(l5), geschnitten \(erw))"))
        }
        return (rpu, rpuBilder)
    }

    /// HDR10+-Daten der Quelle als JSON-Datei (nil = keine)
    private func hdr10plusSichern(_ f: Fakten, _ w: Arbeit) throws -> String? {
        let T = w.T
        guard f.farbe == .pq && f.codec == "hevc" else { return nil }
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
            log("    HDR10+ gefunden und gesichert")
            return T("hdr10plus.json")
        }
        guard f.hdr10plus else { return nil }
        try Abbruch.aktuell.pruefe()
        let grund = ((try? String(contentsOfFile: T("hdr10p.b"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        log("    HDR10+: hdr10plus_tool scheitert (\(grund.split(separator: "\n").last.map(String.init) ?? "-")) - zweiter Versuch mit --skip-validation")
        let rb = try extrahiere(true)
        if rb != 0 {
            try Abbruch.aktuell.pruefe()
            throw VTFehler("HDR10+-Daten nicht auslesbar (hdr10plus_tool, auch mit --skip-validation)", art: .programm, programm: "hdr10plus_tool",
                           details: (try? String(contentsOfFile: T("hdr10p.b"), encoding: .utf8)).map { ende($0, 1500) })
        }
        w.hdr10pOhnePruefung = true
        log("    HDR10+ gesichert (--skip-validation)")
        return T("hdr10plus.json")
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
    /// Einlesen die Startzeit heraus) = der Wert, den ffprobe direkt aus der Quelle liest, ohne den gemeinsamen Vorlauf (Test T2 11.12.: 3 Testdateien mit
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
}
