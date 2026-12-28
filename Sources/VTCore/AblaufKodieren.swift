// Teil 2: Abschnittszahl, Entrauschen und Kodieren mit vtenc.
import Foundation

extension Kodierer {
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
        let segmente = try abschnittszahl(f, p, T)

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

    /// App: Abschnittszahl dieses Macs (einmal gemessen, je Chip + macOS gemerkt); Messfehler -> Standard
    private func abschnittszahl(_ f: Fakten, _ p: Plan, _ T: (String) -> String) throws -> Int {
        guard optionen.segmenteAuto else { return max(1, optionen.segmente) }
        if let t = Tempospeicher.geltend() {
            if case .gemessenAm(let d) = t.herkunft { log("    Abschnitte: \(t.abschnitte) (gemessen am \(Tempospeicher.datumText(d)))") }
            else { log("    Abschnitte: \(t.abschnitte) (Tempo-Liste fuer \(Tempospeicher.chip))") }
            protokoll.melde(.abschnitte(t.abschnitte, t.herkunft))
            return t.abschnitte
        }
        if p.staerke == 0 {   // ohne Filter nicht messen: die Probe wuerde das reine Encoder-Tempo merken
            log("    Abschnitte: \(SEGMENTE) (ohne Entrauschen nicht gemessen)")
        } else {
            do { return try messeTempo(f, p, T) } catch {
                try Abbruch.aktuell.pruefe()
                log("    Tempo-Messung fehlgeschlagen (\(error)) -> \(SEGMENTE) Abschnitte, nichts gespeichert")
            }
        }
        protokoll.melde(.abschnitte(SEGMENTE, .standard))
        return SEGMENTE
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

    /// vtenc: stdout sammeln (ERGEBNIS/DATEI/MESSDATEI); FORTSCHRITT-Zeilen werden Ereignisse; FEHLER-/Hinweis-Zeilen kommen
    /// ins Protokoll, die letzten Meldungen (ohne laufende Bildzaehler) gehen als Details an einen Fehler.
    func laufVtenc(_ args: [String]) throws -> (Int32, String, String) {
        let pr = try Process.programm(args)
        let o = Pipe(), e = Pipe()
        pr.standardOutput = o; pr.standardError = e
        let zeilen = Zeilenleser(), meldungen = Geschuetzt<[String]>([])
        e.fileHandleForReading.readabilityHandler = { [protokoll] h in
            for z in zeilen.dazu(h.availableData) {
                if z.hasPrefix("FORTSCHRITT ") {
                    let t = z.split(separator: " ")
                    if t.count >= 4, let b = Int(t[1]), let g = Int(t[2]), let fps = Double(t[3]) {
                        protokoll.melde(.kodieren(bilder: b, gesamt: g, fps: fps))
                        if g > 0 { protokoll.melde(.fortschritt(.kodieren, Double(b) / Double(g))) }
                    }
                } else if !z.hasPrefix("  Bild ") {
                    meldungen.aendern { $0.append(z); if $0.count > 40 { $0.removeFirst() } }
                    if z.hasPrefix("FEHLER") || z.hasPrefix("Hinweis") { protokoll.log("    vtenc: " + z) }
                }
            }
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
        return (pr.terminationStatus, String(decoding: od, as: UTF8.self), meldungen.wert.joined(separator: "\n"))
    }
}
