// Schwarze Balken und Rausch-Index an 20 Stellen der Quelle (ffmpeg liest direkt aus dem MKV). Abbrechen wirkt je Stelle:
// lauf() startet nach "Abbrechen" kein Programm mehr und beendet das Warten sofort.
import Foundation

let MESSSTELLEN = 20        // 20 Stellen fuer Rauschen und Balken

func zeitpunkt(_ dauer: Double, _ k: Int) -> String {
    String(format: "%.2f", dauer * (0.05 + 0.9 * Double(k) / Double(MESSSTELLEN - 1)))
}

/// Messstelle gescheitert: ein Speicherfehler (Tabelle Speicherfehler) beendet die Analyse - sonst kaemen bei einem Ausfall
/// still "keine Balken" und Standard-Entrauschen heraus (gefunden 11.12.). Andere Fehler (z. B. ein Schwarzbild, nicht
/// dekodierbare Stelle) ueberspringen die Stelle wie bisher. Auch bei Fehlercode 0: ffmpeg endet nach einem Lesefehler mit 0.
func pruefeMessstelle(_ r: Lauf, _ was: String) throws {
    guard let art = Speicherfehler.art(text: r.fehlerText) else { return }
    throw VTFehler("\(was): Quelle nicht lesbar", art: art, programm: "ffmpeg",
                   details: ende(r.fehlerText.trimmingCharacters(in: .whitespacesAndNewlines), 1500))
}

/// ((oben, unten, links, rechts), gueltige Stellen) - vorsichtig: Minimum ueber alle Stellen, Schwarzbilder zaehlen
/// nicht; genaue Raender aus cropdetect x1/x2/y1/y2, je Seite auf gerade Zahl abgerundet (4:2:0). `stelle` meldet jede
/// beginnende Stelle (1...MESSSTELLEN) fuer die Fortschrittsanzeige.
func erkenneBalken(_ src: String, _ dauer: Double, _ w: Int, _ h: Int, _ dv5: DV5Probe? = nil,
                   stelle: (Int) -> Void = { _ in }) throws -> (Raender, Int) {
    var werte: [(Int, Int, Int, Int)] = []
    for k in 0..<MESSSTELLEN {
        stelle(k + 1)   // Stelle k+1 beginnt
        var ein = ["-ss", zeitpunkt(dauer, k), "-i", src], grenze = "0.08"
        if let p = dv5 {   // Profil 5: Schwelle derselben Helligkeit (81 von 1023 im ueblichen Bereich) in Rohwerten dieser Stelle
            guard let s = try p.messstelle(zeitpunkt(dauer, k), "Balkensuche") else { continue }
            ein = ["-i", s.datei]; grenze = String(format: "%.5f", Double(s.helligkeit.lastIndex { $0 <= 81 } ?? 0) / 1023)
        }
        // -threads 4: Software-Dekoder sonst ~700 % CPU (gemessen); Ergebnis gleich
        let r = try lauf(["ffmpeg", "-hide_banner", "-nostdin", "-threads", "4"] + ein + ["-map", "0:v:0", "-frames:v", "24",
                          "-vf", "cropdetect=limit=\(grenze):round=1:reset=0", "-f", "null", "-"], pruefen: false)
        try pruefeMessstelle(r, "Balkensuche")
        let zeilen = r.fehlerText.split(separator: "\n").filter { $0.contains(" y2:") && $0.contains(" x1:") }
        guard let z = zeilen.last else { continue }
        var f: [String: Int] = [:]
        for x in z.split(separator: " ") {
            let t = x.split(separator: ":", maxSplits: 1).map(String.init)
            if t.count == 2, ["x1", "x2", "y1", "y2"].contains(t[0]) { f[t[0]] = Int(t[1]) }
        }
        guard let x1 = f["x1"], let x2 = f["x2"], let y1 = f["y1"], let y2 = f["y2"] else { continue }
        if Double(x2 - x1 + 1) < Double(w) * 0.4 || Double(y2 - y1 + 1) < Double(h) * 0.4 || x1 < 0 || y1 < 0 { continue }
        werte.append((y1, h - 1 - y2, x1, w - 1 - x2))
    }
    if werte.count < MESSSTELLEN / 3 { return (Raender(), werte.count) }
    func seite(_ v: [Int]) -> Int { max(0, v.min()!) / 2 * 2 }
    return (Raender(oben: seite(werte.map { $0.0 }), unten: seite(werte.map { $0.1 }), links: seite(werte.map { $0.2 }), rechts: seite(werte.map { $0.3 })),
            werte.count)
}

/// Rausch-Index (10-bit-Helligkeit, little endian): diagonaler Haar-Koeffizient auf 2-Pixel-Raster, die 10 % staerksten
/// Werte (Kanten) ausgeklammert, RMS/2 in 10-bit-Stufen. Liefert (Index, mittlere Helligkeit).
func rauschIndex(_ raw: Data, _ w: Int, _ h: Int) -> (Double, Double) {
    let y: [UInt16] = raw.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
    var q: [Int] = []
    q.reserveCapacity((h / 2) * (w / 2))
    var r = 0
    while r < h - 2 {
        let a = r * w, b = (r + 2) * w
        var x = 0
        while x < w - 2 {   // je vier Bildpunkte im Abstand 2
            let p = Int(y[a + x]), s = Int(y[a + x + 2]), t = Int(y[b + x]), u = Int(y[b + x + 2])
            q.append(abs(p - s - t + u))
            x += 2
        }
        r += 2
    }
    q.sort()
    let k = 0.9 * Double(q.count - 1)
    let lo = Int(k)
    let grenze = Double(q[lo]) + Double(q[min(lo + 1, q.count - 1)] - q[lo]) * (k - Double(lo))
    var summe: Int64 = 0, n = 0
    for v in q where Double(v) <= grenze { summe += Int64(v * v); n += 1 }
    var hell: Int64 = 0
    for v in y { hell += Int64(v) }
    return ((Double(summe) / Double(n)).squareRoot() / 2.0, Double(hell) / Double(y.count))
}

/// Rauschen an MESSSTELLEN Stellen, Mitte der Bildflaeche OHNE Balken (hoechstens 1920x1080); sehr dunkle Bilder zaehlen
/// nicht. (Mittelwert oder nil, Einzelwerte gerundet auf 2 Stellen).
func messeRauschen(_ src: String, _ dauer: Double, _ w: Int, _ h: Int, _ balken: Raender, _ dv5: DV5Probe? = nil,
                   stelle: (Int) -> Void = { _ in }) throws -> (Double?, [Double]) {
    let (oben, unten, links, rechts) = (balken.oben, balken.unten, balken.links, balken.rechts)
    let aw = w - links - rechts, ah = h - oben - unten
    let cw = min(1920, aw - aw % 2), ch = min(1080, ah - ah % 2)
    let cx = links + (aw - cw) / 2, cy = oben + (ah - ch) / 2
    var werte: [Double] = []
    for k in 0..<MESSSTELLEN {
        stelle(k + 1)   // Stelle k+1 beginnt
        if let p = dv5 {   // Profil 5: mittleres Bild des Stuecks, mit seiner Kurve in die uebliche Helligkeit umgerechnet
            guard let s = try p.messstelle(zeitpunkt(dauer, k), "Rauschmessung"), let y = try dv5Helligkeit(s.datei, s.vomEnde, cw, ch, cx, cy) else { continue }
            let (idx, hell) = rauschIndex(y.withUnsafeBytes { b in
                Data(bytes: b.bindMemory(to: UInt16.self).map { s.helligkeit[min(Int($0), 1023)] }, count: cw * ch * 2) }, cw, ch)
            if hell >= 100 { werte.append(pyRound2(idx)) }
            continue
        }
        let r = try lauf(["ffmpeg", "-v", "error", "-nostdin", "-threads", "4", "-ss", zeitpunkt(dauer, k), "-i", src, "-map", "0:v:0", "-frames:v", "1",
                          "-vf", "crop=\(cw):\(ch):\(cx):\(cy),format=gray10le", "-f", "rawvideo", "-"], pruefen: false)
        try pruefeMessstelle(r, "Rauschmessung")
        if r.status != 0 || r.daten.count != cw * ch * 2 { continue }
        let (idx, hell) = rauschIndex(r.daten, cw, ch)
        if hell >= 100 { werte.append(pyRound2(idx)) }   // 64 = Schwarz (10 bit, begrenzter Bereich)
    }
    if werte.count < 4 { return (nil, werte) }
    return (werte.reduce(0, +) / Double(werte.count), werte)
}
