// Prozentanzeige pruefen ohne zu kodieren: die echte Rechnung der App (zeitenAktualisieren, gesamtAnteil, listeRest) laeuft
// sekundenweise mit gemessenen Zeiten echter Filme; verglichen wird mit dem wahren Stand. Aufruf: prozenttest.sh
import Foundation
struct F { let ein: Double, sich: Double, bilder: Int, fps: Double, nach: Double, vers: Double, gb: Double }
// Einlesen, Sichern, Bilder, Bilder/s, Nacharbeit, Verschieben (s), Ergebnis GB - aus Protokollen eines M4
let echt = [F(ein: 213, sich: 25, bilder: 141027, fps: 35.8, nach: 85, vers: 12, gb: 10.9), F(ein: 190, sich: 26, bilder: 129739, fps: 36.8, nach: 71, vers: 9, gb: 9.3),
            F(ein: 205, sich: 27, bilder: 133563, fps: 47.9, nach: 81, vers: 9, gb: 10.4), F(ein: 183, sich: 25, bilder: 117649, fps: 48.8, nach: 85, vers: 9, gb: 10.0),
            F(ein: 224, sich: 32, bilder: 213213, fps: 46.4, nach: 150, vers: 25, gb: 18.7), F(ein: 219, sich: 27, bilder: 175587, fps: 46.1, nach: 83, vers: 11, gb: 10.9)]
let ANLAUF = 5.0
@MainActor func fuelle(_ e: Eintrag, _ f: F) {   // was die Analyse liefert
    e.quellBytes = Int64(f.ein * 234e6); e.schaetzBilder = f.bilder; e.klasse = .uhd; e.staerke = 0.89; e.zielGroesse = (3840, 1600); e.stand = .bereit
}
@MainActor func lauf(_ name: String, _ filme: [F], analysiertAb: [Double], fertigVorher: Int = 0, dazu: [Int: Double] = [:], ausfuehrlich: Bool = false) {
    let m = AppModell(vtenc: "/dev/null"); m.kodatVerhaeltnis = 0.25
    let alle = filme.indices.map { Eintrag(quelle: URL(fileURLWithPath: "/x/\($0).mkv", isDirectory: false)) }
    m.liste = alle.indices.filter { dazu[$0] == nil }.map { alle[$0] }
    let t0 = Date()
    // Fahrplan: ein Kodierer, ein Neben-Strang (Einlesen des naechsten geht dem Abschluss des vorigen vor)
    struct P { var a = 0.0, b = 0.0, c = 0.0, d = 0.0, e = 0.0, g = 0.0 }   // Einlesen a-b, Kodieren c-d, Abschluss e-g
    var plan = [P](repeating: P(), count: filme.count), neben = 0.0, hw = 0.0
    for i in filme.indices where i >= fertigVorher {
        let f = filme[i]
        plan[i].a = max(neben, analysiertAb[i]); plan[i].b = plan[i].a + f.ein + f.sich; neben = plan[i].b
        plan[i].c = max(hw, plan[i].b); plan[i].d = plan[i].c + ANLAUF + Double(f.bilder) / f.fps; hw = plan[i].d
        if i > fertigVorher { plan[i-1].e = max(plan[i-1].d, neben); plan[i-1].g = plan[i-1].e + filme[i-1].nach + filme[i-1].vers; neben = plan[i-1].g }
    }
    let l = filme.count - 1; plan[l].e = max(plan[l].d, neben); plan[l].g = plan[l].e + filme[l].nach + filme[l].vers
    let ende = plan[l].g
    for i in 0..<fertigVorher { let e = alle[i]; e.stand = .fertig; e.ergebnisBytes = Int64(filme[i].gb * 1e9); e.ergebnisSekunden = filme[i].ein + filme[i].sich + Double(filme[i].bilder) / filme[i].fps + filme[i].nach }
    var listeAbw = 0.0, listeAbwT = 0.0, listeHang = 0.0, letzteAnzeige = "", seit = 0.0, hundert = 0.0, etaAbw1 = 0.0, etaAbw = 0.0, rueck = 0
    var filmAbw = 0.0, filmHundert = 0.0, filmHang = 0.0, filmLetzt = "", filmSeit = 0.0, hangBei = "", kodHundert = 0.0, letztP = -1
    var t = 0.0
    while t < ende {
        let jetzt = t0.addingTimeInterval(t); m.jetzt = jetzt
        for i in filme.indices where i >= fertigVorher {
            let e = alle[i], f = filme[i], p = plan[i]
            if let d = dazu[i], t >= d, !m.liste.contains(where: { $0.id == e.id }) { m.liste.append(e) }
            if t >= analysiertAb[i] && e.stand == .analyse { fuelle(e, f) }
            guard t >= p.a else { continue }
            e.lauf.start = t0.addingTimeInterval(p.a); e.lauf.jetzt = jetzt
            e.lauf.wartezeit = max(0, min(t, p.c) - p.b) + (t > p.d ? min(t, p.e) - p.d : 0)
            switch t {
            case ..<p.b: e.stand = .einlesen; e.lauf.schritt = t < p.a + f.ein ? .einlesen : .sichern; e.lauf.schrittAnteil = t < p.a + f.ein ? (t - p.a) / f.ein : 0
            case ..<p.c: e.stand = .vorbereitet
            case ..<p.d:
                e.stand = .kodieren; e.lauf.schritt = .kodieren; let k = t - p.c
                e.lauf.gesamt = f.bilder; e.lauf.bilder = min(f.bilder, Int(max(0, k - ANLAUF) * f.fps)); e.lauf.fps = k > 0 ? Double(e.lauf.bilder) / k : 0
                e.lauf.schrittAnteil = Double(e.lauf.bilder) / Double(f.bilder)
                if prozent(e.lauf.schrittAnteil) == prozent(1) && e.lauf.bilder < f.bilder { kodHundert += 1 }
            case ..<p.e: e.stand = .kodiert
            case ..<p.g:
                e.stand = .abschluss; e.lauf.abschlussStart = t0.addingTimeInterval(p.e)
                e.lauf.schritt = t < p.e + f.nach ? .zusammensetzen : .verschieben; e.lauf.schrittAnteil = t < p.e + f.nach ? 0 : (t - p.e - f.nach) / f.vers
            default: if e.stand != .fertig { e.stand = .fertig; e.lauf.fertig = true; e.ergebnisBytes = Int64(f.gb * 1e9) }
            }
        }
        m.zeitenAktualisieren()
        // wahr: Anteil der Liste an der Zeit; schon fertige Filme zaehlen mit ihrer Kodierdauer
        // kommen Filme spaeter dazu, gilt der Vergleich erst danach
        let gueltig = t > (dazu.values.max() ?? -1) + 200
        let vorher = (0..<fertigVorher).reduce(0.0) { $0 + Double(filme[$1].bilder) / filme[$1].fps }
        let wahr = (vorher + t) / (vorher + ende), s = prozent(m.listeAnteil), pz = Int(m.listeAnteil * 100 + 0.5)
        if gueltig && abs(m.listeAnteil - wahr) > listeAbw { listeAbw = abs(m.listeAnteil - wahr); listeAbwT = t }
        if s == letzteAnzeige { if t - seit > listeHang { listeHang = t - seit; hangBei = s } } else { seit = t; letzteAnzeige = s }
        if pz < letztP { rueck += 1 }; letztP = pz
        if s == prozent(1) { hundert += 1 }
        let eta = gueltig ? abs(m.listeRest - (ende - t)) : 0; if t < 90 + plan[fertigVorher].c && t > plan[fertigVorher].c { etaAbw1 = max(etaAbw1, eta) }; etaAbw = max(etaAbw, eta)
        let e0 = alle[fertigVorher], p0 = plan[fertigVorher]
        if t < p0.g {
            let ges = p0.g - p0.a - (p0.c - p0.b) - (p0.e - p0.d), w = e0.lauf.vergangen / ges
            filmAbw = max(filmAbw, abs(e0.lauf.gesamtAnteil - w))
            let fs = prozent(e0.lauf.gesamtAnteil); if fs == prozent(1) { filmHundert += 1 }
            if fs == filmLetzt { if e0.stand != .kodiert && e0.stand != .vorbereitet { filmHang = max(filmHang, t - filmSeit) } else { filmSeit = t } } else { filmSeit = t; filmLetzt = fs }
        }
        if ausfuehrlich && Int(t) % Int(ende / 14) == 0 { print(String(format: "   %5.0f s  Liste wahr %3.0f %%  zeigt %@  Rest wahr %4.0f min  zeigt %4.0f min", t, wahr * 100, s, (ende - t) / 60, m.listeRest / 60)) }
        t += 1
    }
    print(String(format: "%@\n  Liste: groesste Abweichung %.0f Punkte (bei %.0f min), laengster Stillstand %.0f min (bei %@), Ruecksprünge %d, zeigt 100 %% vor dem Ende: %.0f s", name, listeAbw * 100, listeAbwT / 60, listeHang / 60, hangBei, rueck, hundert))
    print(String(format: "  Restzeit: groesster Fehler in den ersten 90 s des Kodierens %.0f min, insgesamt %.0f min", etaAbw1 / 60, etaAbw / 60))
    print(String(format: "  Film 1: groesste Abweichung %.0f Punkte, Stillstand %.0f s, 100 %% vor dem Ende: %.0f s; „Kodieren 100 %%“ zu frueh (alle Filme): %.0f s", filmAbw * 100, filmHang, filmHundert, kodHundert))
}
MainActor.assumeIsolated {
    print("prozent(0.996) =", prozent(0.996), " prozent(0.999) =", prozent(0.999), " prozent(0.29) =", prozent(0.29), " prozent(1) =", prozent(1))
    lauf("A) ein Film", [echt[2]], analysiertAb: [0])
    lauf("B) sechs Filme, alle analysiert", echt, analysiertAb: [0, 0, 0, 0, 0, 0])
    lauf("C) sechs Filme, gestartet, waehrend die Analyse noch laeuft (45 s je Film)", echt, analysiertAb: [0, 45, 90, 135, 180, 225], ausfuehrlich: true)
    lauf("D) Neustart der App: drei fertig, drei offen", echt, analysiertAb: [0, 0, 0, 0, 0, 0], fertigVorher: 3, ausfuehrlich: true)
    lauf("E) drei Filme, nach 100 min drei weitere dazu (Analyse 45 s je Film)", echt, analysiertAb: [0, 0, 0, 6045, 6090, 6135], dazu: [3: 6000, 4: 6000, 5: 6000], ausfuehrlich: true)
}
