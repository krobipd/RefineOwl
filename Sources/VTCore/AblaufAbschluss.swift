// Teil 3: Dolby Vision erzeugen, Metadaten einsetzen, zusammensetzen, verschieben.
import Foundation

extension Kodierer {
    /// Teil 3 (Neben-Strang): DV erzeugen, einsetzen, zusammensetzen, pruefen, verschieben. Jeder Schritt laesst seine
    /// Eingabe stehen, bis seine Ausgabe vollstaendig ist -> nach einem Fehler setzt ein neuer Aufruf beim ersten offenen
    /// Schritt fort (Fortsetzen).
    public func abschliessen(_ w: Arbeit) throws -> Ergebnis {
        do { return try abschliessenInnen(w) } catch { w.pauseSeit = Date(); throw protokolliere(error) }
    }

    func abschliessenInnen(_ w: Arbeit) throws -> Ergebnis {
        guard let f = fakten, let p = plan else { throw VTFehler("erst analysieren", art: .intern) }
        let ziel = p.ziel, tStart = w.start
        w.weiter()
        let T = w.T
        let bilder = w.bilder
        try platzFuerZusammenbau(w)
        if let art = p.dvErzeugen, let m = f.mastering, !w.dvFertig {
            try dolbyVisionErzeugen(art, m, f, w)
            w.dvFertig = true
        }
        if w.rpu != nil && w.rpuBilder != bilder {
            throw VTFehler("RPU hat \(w.rpuBilder) Bilder, Video \(bilder) - Dolby Vision waere verschoben", art: .pruefung)
        }

        if !w.zusammengesetzt {
            try metadatenEinsetzen(w)
            try zusammensetzen(f, p, w)
            w.zusammengesetzt = true
            try Abbruch.aktuell.pruefe()
        }

        if !w.geprueft {   // 6) Pruefen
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

    /// Platz fuer den Zusammenbau: Kodat + Tonspuren zusaetzlich (Spitze 2 x Kodat + 2 x Tonspuren) - nur solange die
    /// Abschnitte noch nicht zusammengehaengt sind
    private func platzFuerZusammenbau(_ w: Arbeit) throws {
        guard w.hevc == nil && !w.zusammengesetzt else { return }
        let kodatBytes = w.teile.reduce(Int64(0)) { $0 + Platz.groesse($1) }, tonBytes = Platz.groesse(w.T("aux.mka"))
        let freiZ = Platz.frei(optionen.tempBasis) - platzVorbehalt()
        if freiZ < kodatBytes + tonBytes + Platz.boden {
            throw VTFehler(String(format: "zu wenig Platz fuer den Zusammenbau in %@: %.0f GB frei, gebraucht ~%.0f GB", optionen.tempBasis,
                                  Double(freiZ) / 1e9, Double(kodatBytes + tonBytes + Platz.boden) / 1e9),
                           anzeige: "Zu wenig Platz für den Zusammenbau: \(groesseText(freiZ)) frei, gebraucht etwa \(groesseText(kodatBytes + tonBytes + Platz.boden))",
                           art: .platzMac)
        }
    }

    private func dolbyVisionErzeugen(_ art: DVErzeugung, _ m: Mastering, _ f: Fakten, _ w: Arbeit) throws {
        let bilder = w.bilder
        log("    Dolby Vision erzeugen ...")
        try schritt(.dvErzeugen)
        var h10: [(Int, Int)]? = nil
        if art == .hdr10plus {
            var grund: String?
            if let hp = w.hdr10p { (h10, grund) = try hdr10plusSzenen(hp, bilder) } else { grund = "HDR10+ nicht auslesbar" }
            if let g = grund { log("    HINWEIS: \(g) - Dolby Vision nur aus eigener Messung") }
        }
        let (r, _, text) = try erzeugeRPU(try leseMessung(w.messdateien, bilder), m, f.cll, h10, fps: Bruch(f.fps)?.wert ?? 24, w.T)
        w.rpu = r; w.rpuBilder = bilder
        log("    " + text)
    }

    /// 4) Dynamische Metadaten wieder einsetzen
    private func metadatenEinsetzen(_ w: Arbeit) throws {
        let T = w.T
        if w.hevc == nil || (w.rpu != nil && !w.dvEingesetzt) || (w.hdr10p != nil && !w.h10Eingesetzt) {
            log("4/6 Dolby Vision / HDR10+ einsetzen ...")
            try schritt(.einsetzen)
        }
        if w.hevc == nil {
            try abschnitteAnhaengen(w.teile, T("enc.hevc"))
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
    }

    /// Abschnitte aneinanderhaengen (jeder beginnt mit IDR-Bild + Parametersaetzen). Die Abschnitte bleiben, bis
    /// die neue Datei vollstaendig ist (bis 1.2.1 wurden sie dabei schon geloescht - ein Fehler hier kostete das Kodieren).
    /// Die Platzspitze steigt dadurch nicht ueber die beim Zusammensetzen (2 x Kodat + Ton).
    private func abschnitteAnhaengen(_ teile: [String], _ ziel: String) throws {
        FileManager.default.createFile(atPath: ziel, contents: nil)
        guard let ausDatei = FileHandle(forWritingAtPath: ziel) else { throw VTFehler("enc.hevc nicht anlegbar", art: .intern) }
        do {
            for teil in teile {
                let pr = try Process.programm(annexB(teil))
                let ep = Pipe()
                pr.standardOutput = ausDatei; pr.standardError = ep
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
        for teil in teile { try? FileManager.default.removeItem(atPath: teil) }
    }

    /// 5) Muxen: Video + Ton + Untertitel + Kapitel
    private func zusammensetzen(_ f: Fakten, _ p: Plan, _ w: Arbeit) throws {
        let T = w.T
        log("5/6 MKV zusammensetzen ...")
        try schritt(.zusammensetzen)
        let auxIDs = try jsonObjekt(try lauf(["mkvmerge", "-J", T("aux.mka")]).daten).a("tracks").map { $0.i("id") }
        let soll1 = p.ton.count + p.untertitel.count
        if auxIDs.count != soll1 { throw VTFehler("aux.mka hat \(auxIDs.count) Spuren statt \(soll1)", art: .pruefung) }
        let order = ["0:0"] + auxIDs.map { "1:\($0)" }
        let titel = f.mkv.o("container").o("properties").s("title")
        // Standard-Kapitelliste aus Schritt 1 (MKV-Quelle); sonst bringt aux.mka die Kapitel mit (andere Formate, Zwischenstand von 1.4.0)
        let kapitel = FileManager.default.fileExists(atPath: T("kapitel.xml")) ? ["--chapters", T("kapitel.xml")] : []
        let cmd5 = ["mkvmerge", "-o", T("final.mkv")] + (titel.map { ["--title", $0] } ?? []) + kapitel + videoAngaben(f, p, w.zeiten) + [w.hevc!] + spurAngaben(p, auxIDs) + [T("aux.mka"),
                    "--track-order", order.joined(separator: ",")]
        let r5 = try lauf(cmd5, pruefen: false)
        if r5.status != 0 && r5.status != 1 {   // 1 = nur Warnungen
            try Abbruch.aktuell.pruefe()
            throw VTFehler("mkvmerge fehlgeschlagen (Fehlercode \(r5.status))", art: .programm, programm: "mkvmerge", details: ende(r5.ausgabe, 1500))
        }
        try? FileManager.default.removeItem(atPath: w.hevc!); w.hevc = nil
    }

    /// mkvmerge-Schalter fuer die Videospur: Bildrate oder Zeitpunkte, Farbe, HDR-Werte, Anzeigegroesse
    private func videoAngaben(_ f: Fakten, _ p: Plan, _ zeiten: String?) -> [String] {
        let (pc, tc, mc) = f.sdr.map { ($0.primaries, 1, $0.matrix) } ?? f.farbe.mkvCodes
        var vid = (zeiten.map { ["--timestamps", "0:\($0)"] } ?? ["--default-duration", "0:\(f.fps)fps"]) + ["--color-primaries", "0:\(pc)", "--color-transfer-characteristics", "0:\(tc)",
                   "--color-matrix-coefficients", "0:\(mc)", "--color-range", "0:1", "--color-bits-per-channel", "0:10",
                   "--chroma-siting", "0:1,\(f.v.s("chroma_location") == "left" ? 2 : 1)"]
        if f.bildpunkt != nil { let (aw, ah) = f.anzeige(p.zielW, p.zielH); vid += ["--display-dimensions", "0:\(aw)x\(ah)"] }
        if let m = f.mastering {
            vid += ["--chromaticity-coordinates", "0:" + m.mkvChroma, "--white-color-coordinates", "0:" + m.mkvWeiss,
                    "--max-luminance", "0:" + m.max, "--min-luminance", "0:" + m.min]
        }
        if let c = f.cll { vid += ["--max-content-light", "0:\(c.0)", "--max-frame-light", "0:\(c.1)"] }
        return vid
    }

    /// mkvmerge-Schalter fuer die Ton- und Untertitelspuren aus aux.mka
    private func spurAngaben(_ p: Plan, _ auxIDs: [Int]) -> [String] {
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
        return srcopt
    }

    /// Verschieben im normalen Ablauf. Scheitert es (auch "Zieldatei gibt es schon"), kommt die fertige, gepruefte Datei in den
    /// Ordner "RefineOwl" (Filme-Ordner) und geht nicht verloren; die App setzt von dort fort.
    /// Auch beim Abbrechen (Liste abbrechen, App beenden) kommt der fertige Film dorthin (bis 1.3.2 wurde er mit
    /// den Zwischendateien geloescht) - der Fehler bleibt dann "abgebrochen".
    func verschiebeAnsZiel(_ von: String, _ ziel: String, _ w: Arbeit) throws -> Int64 {
        do {
            return try Kodierer.insZiel(von, ziel, ersetzen: optionen.zielErsetzen, altePart: altePart, partMerken: partMerken) { [protokoll] in
                protokoll.melde(.fortschritt(.verschieben, $0))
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
}
