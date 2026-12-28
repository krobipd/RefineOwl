// Selbst-messende Abschnittszahl: beim ersten Kodieren auf einem Chip misst die App
// einmal, wie viele gleichzeitige Abschnitte dieser Mac schafft, und merkt es sich je Chip + macOS-Hauptversion.
// Hintergrund (gemessen 08.12., M4): Filter und Encoder teilen sich die video encode engine -> M4/M5 Pro sind bei 2
// Abschnitten am Ende; M5 Max (2 encode engines) / Ultra (4) sollten von mehr Abschnitten profitieren.
// Speicher: abschnitte.json in der Ablage (Application Support), Schluessel "<Chip>|<macOS>" (MacWerte).
// Seit 1.6.0 erspart die Tempo-Liste (TempoListe.swift) bekannten Chips die Messung; eine eigene Messung hat Vorrang.
import Foundation

public struct TempoMessung: Codable, Sendable {
    public var chip: String
    public var macos: Int
    public var abschnitte: Int
    public var fps: [String: Double]
    public var datum: Date
    /// Bildgroesse der Probe ("3840x1600", seit 1.6.0): die fps gelten nur dafuer, die Abschnittszahl haengt am Verhaeltnis der Werte
    public var bild: String?
    public init(chip: String, macos: Int, abschnitte: Int, fps: [String: Double], datum: Date, bild: String?) {
        self.chip = chip; self.macos = macos; self.abschnitte = abschnitte; self.fps = fps; self.datum = datum; self.bild = bild
    }
}

/// Abschnittszahl, die auf diesem Mac gilt, und woher sie kommt
public struct TempoWert: Equatable, Sendable {
    public var abschnitte: Int
    public var herkunft: AbschnittHerkunft
}

public enum Tempospeicher {
    /// Laenge des Stuecks aus der Filmmitte, an dem gemessen wird (s)
    public static func messFenster(_ dauer: Double) -> Double { min(20, dauer * 0.6) }
    static let werte = MacWerte<TempoMessung>("abschnitte.json")
    /// "Neu messen" gewuenscht: bis zur naechsten eigenen Messung gilt auch die Tempo-Liste nicht
    static let selbst = MacWerte<Bool>("selbst-messen.json")
    /// einmal ermittelt (die Oberflaeche fragt lesen() bei jedem Neuzeichnen)
    public static let chip: String = {
        var n = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &n, nil, 0)
        var b = [UInt8](repeating: 0, count: max(n, 1))
        return sysctlbyname("machdep.cpu.brand_string", &b, &n, nil, 0) == 0 ? String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) : "?"
    }()
    /// Messung fuer diesen Mac (Chip + macOS-Hauptversion) oder nil
    public static func lesen() -> TempoMessung? { werte.lesen() }

    /// Was gilt: die eigene Messung, sonst der Eintrag der Tempo-Liste. nil = der naechste Film mit Entrauschen misst
    public static func geltend() -> TempoWert? {
        if let m = lesen() { return TempoWert(abschnitte: m.abschnitte, herkunft: .gemessenAm(m.datum)) }
        if selbst.lesen() == true { return nil }
        return TempoListe.eintrag(chip).map { TempoWert(abschnitte: $0.sections, herkunft: .tempoListe) }
    }

    public static func schreiben(_ m: TempoMessung) throws { try werte.aendern { $0 = m }; try selbst.aendern { $0 = nil } }

    /// Einstellungen "Neu messen": Messung dieses Macs vergessen, der naechste Film misst wieder
    public static func vergessen() throws { try selbst.aendern { $0 = true }; try werte.aendern { $0 = nil } }

    public static func datumText(_ d: Date) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "dd.MM.yyyy"; return f.string(from: d) }
}

extension Kodierer {
    /// Misst an einem Stueck aus der Filmmitte (bis 20 s, nur gelesen, nicht geschnitten) 1-4 Abschnitte (bringen 4 mehr als
    /// 10 % gegenueber 2: auch 6 und 8) mit den echten Einstellungen, in ZWEI Durchgaengen; je Zahl zaehlt der bessere Wert
    /// (eine Stoerung macht eine Probe nur langsamer - einzelne Proben lagen am M4 bis 17 % daneben, Ursache ungeklaert).
    /// Gewertet wird das Tempo zwischen 20 und 80 % der Bilder (vtenc fps_mitte; ohne Anlauf/Auslauf, 3-8 % ueber den
    /// Gesamt-fps). Wahl = kleinste Zahl, die hoechstens 10 % hinter der schnellsten liegt (M4 08.12.: 31/37/38-39/35-39 -> 2).
    func messeTempo(_ f: Fakten, _ p: Plan, _ T: (String) -> String) throws -> Int {
        log("Tempo dieses Macs messen (einmalig) ...")
        try schritt(.tempo)
        let fenster = Tempospeicher.messFenster(f.dauer), start = max(0, f.dauer / 2 - fenster / 2)
        var fps: [Int: Double] = [:]
        func probe(_ n: Int) throws -> Double {
            let cmd = vtencBasis(f, p, T, aus: T("tempo.mov"), segmente: n) + ["--bereich", String(format: "%.2f:%.2f", start, fenster)]
            let (rc, aus, meldungen) = try laufVtenc(["/usr/bin/nice", "-n", "10"] + cmd)
            for z in aus.split(separator: "\n") where z.hasPrefix("DATEI ") { try? FileManager.default.removeItem(atPath: String(z.dropFirst(6))) }
            try Abbruch.aktuell.pruefe()
            guard rc == 0, let erg = aus.split(separator: "\n").first(where: { $0.hasPrefix("ERGEBNIS") }),
                  let w = erg.split(separator: " ").first(where: { $0.hasPrefix("fps_mitte=") }) ?? erg.split(separator: " ").first(where: { $0.hasPrefix("fps=") }),
                  let v = Double(w.split(separator: "=")[1]) else {
                throw VTFehler("Tempo-Messung mit \(n) Abschnitt(en) fehlgeschlagen (\(rc))", art: .programm, programm: "vtenc", details: meldungen)
            }
            return v
        }
        let reihe = [1, 2, 3, 4, 4, 3, 2, 1]   // zweiter Durchgang rueckwaerts: gleichmaessig verteilte Stoerungen
        let mehr = [6, 8, 8, 6]
        var proben = reihe.count, gemeldet = 0.0
        for (i, n) in reihe.enumerated() {
            let v = try probe(n); fps[n] = max(fps[n] ?? 0, v)
            // nach dem ersten Durchgang zeigt sich, ob die Zusatzproben noetig werden (bis 1.4.4 stand dann lange "100 %")
            if i == 3 && fps[4]! > 1.1 * fps[2]! { proben += mehr.count }
            gemeldet = max(gemeldet, min(0.99, Double(i + 1) / Double(proben)))
            protokoll.melde(.fortschritt(.tempo, gemeldet))
        }
        if fps[4]! > 1.1 * fps[2]! {   // mehrere encode engines (Max/Ultra)
            for (i, n) in mehr.enumerated() {
                let v = try probe(n); fps[n] = max(fps[n] ?? 0, v)
                gemeldet = max(gemeldet, min(0.99, Double(reihe.count + i + 1) / Double(reihe.count + mehr.count)))
                protokoll.melde(.fortschritt(.tempo, gemeldet))
            }
        }
        let best = fps.values.max()!
        let wahl = fps.keys.sorted().first { fps[$0]! >= 0.9 * best }!
        let m = TempoMessung(chip: Tempospeicher.chip, macos: macOSHauptversion(), abschnitte: wahl,
                             fps: Dictionary(uniqueKeysWithValues: fps.map { (String($0.key), $0.value) }), datum: Date(),
                             bild: "\(p.zielW)x\(p.zielH)")
        try Tempospeicher.schreiben(m)
        log("    " + fps.keys.sorted().map { "\($0): \(String(format: "%.1f", fps[$0]!))" }.joined(separator: " | ") +
            " fps -> \(wahl) Abschnitte (gespeichert fuer \(m.chip), macOS \(m.macos))")
        protokoll.melde(.abschnitte(wahl, .ebenGemessen))
        return wahl
    }
}
