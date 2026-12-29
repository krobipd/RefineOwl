// Dolby-Vision-Anpassung fuer Filme, die nur HDR10 mitbringen (mit HDR10+: dvAusHDR10plus in DolbyVision.swift): Szenen aus der Messung und je Szene Vorgaben fuer
// den Fernseher. Dunkle Szenen werden etwas aufgehellt, grosse gleissende Flaechen abgesenkt, flache Szenen bekommen Lichter
// zurueck. Es aendern sich nur die Dolby-Vision-Daten, nie das Bild. Dieselben Werte stehen in Level 2 (aeltere Geraete) und
// Level 8 (neuere) fuer 100, 600, 1000 und 2000 nits.
import Foundation

private func pq(_ nits: Double) -> Double {   // nits -> PQ 0...1
    let y = pow(max(nits, 0) / 1e4, 0.1593017578125)
    return pow((0.8359375 + 18.8515625 * y) / (1 + 18.6875 * y), 78.84375)
}
private func begrenzt(_ x: Double) -> Double { min(max(x, 0), 1) }
private func mitte(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }

final class DVSzene {
    let a: Int, n: Int                    // erstes Bild, Zahl der Bilder
    let licht: Double, log: Double        // Bildlicht in nits (Mittel; mittlerer Logarithmus)
    let flaeche: Double                   // Flaeche > 300 nits in %: 90-%-Wert der Bilder
    let v: Double                         // Lichter: hoechster 99,9-%-Wert in nits
    let mn: Int, mx: Int, av: Double      // max-RGB in PQ12
    var w = 0.0, wd = 0.0                 // Staerke Absenken / Aufhellen (0...1)
    var bezug = 0.0                       // uebliche Lichter dieses Films bei aehnlichem Bildlicht
    var x0 = 0.0, xx = 0.0, k = 1.0       // Streckung flacher Szenen: Drehpunkt (roh, geglaettet) und Faktor
    var gleitend = false

    init(_ B: ArraySlice<Messbild>) {
        a = B.startIndex; n = B.count
        let z = Double(B.count)
        licht = B.reduce(0) { $0 + $1.licht } / z
        log = B.reduce(0) { $0 + Foundation.log(max($1.licht, 0.01)) } / z
        flaeche = B.map { $0.hell }.sorted()[Int(z * 0.9)]
        v = B.map { $0.p999 }.max()!
        mn = B.map { $0.min }.min()!; mx = B.map { $0.p9999 }.max()!
        av = B.reduce(0) { $0 + $1.mittel } / z
    }
}

// MARK: Szenen

/// Szenenanfaenge: Schnitte aus Histogrammen (szenenSchnitte) gelten, wenn die Kanten sie bestaetigen; weitere nur bei deutlichem
/// Bildwechsel (Blitze, Funken und schnelle Bewegung sind keine). Schwarzblenden trennen ebenfalls.
func dvSzenen(_ B: [Messbild]) -> [Int] {
    let n = B.count
    func umgebung(_ i: Int, _ von: Int, _ bis: Int, _ f: (Messbild) -> Double) -> Double {   // Median der Bilder i-bis..<i-von und i+von+1...i+bis
        let j = (Array((i - bis)..<(i - von)) + Array((i + von + 1)..<(i + bis + 1))).filter { $0 > 0 && $0 < n }
        return j.isEmpty ? 0 : mitte(j.map { f(B[$0]) })
    }
    var R = [Double](repeating: 1, count: n)   // Kantenaehnlichkeit gegenueber der Umgebung (klein = anderes Bild)
    for i in 1..<max(n, 1) { R[i] = B[i].kante / max(umgebung(i, 3, 14) { $0.kante }, 0.05) }
    func hell(_ i: Int) -> Bool { max(B[i - 1].licht, B[i].licht) > 0.05 }
    // staerkster Bruch zuerst, je Bruch eine Grenze (Mindestabstand 4 Bilder)
    var bruch = [Bool](repeating: false, count: n)
    for i in (1..<max(n, 1)).filter({ R[$0] < 0.5 }).sorted(by: { R[$0] != R[$1] ? R[$0] < R[$1] : $0 < $1 })
        where !bruch[max(0, i - 3)...min(n - 1, i + 3)].contains(true) { bruch[i] = true }
    var cuts = Set<Int>()
    for a in szenenSchnitte(B) {
        let q = R[a] < 0.5 ? a : [-1, 1, -2, 2, -3, 3].map { a + $0 }.first { $0 > 0 && $0 < n && bruch[$0] }
        if let q = q, hell(q) { cuts.insert(q) }
    }
    for i in 1..<max(n, 1) where bruch[i] && B[i].hist >= 0.12 && hell(i) {
        let wert = B[i].pix / max(umgebung(i, 1, 6) { $0.pix }, 0.5) / (max(R[i], 0) + 0.1) * min(1, B[i].hist / 0.25)
        if wert >= 8.5 && !((i - 3)...(i + 3)).contains(where: { cuts.contains($0) }) { cuts.insert(i) }
    }
    var starts = cuts.union([0]), i = 0
    while i < n {   // Schwarzblende ab 3 Bildern: Grenze in der Mitte, wenn kein Schnitt in der Naehe ist
        if B[i].p999 >= 0.05 { i += 1; continue }
        var j = i
        while j < n && B[j].p999 < 0.05 { j += 1 }
        let m = (i + j) / 2
        if j - i >= 3 && i > 24 && j < n - 24 && !((m - 23)...(m + 23)).contains(where: { cuts.contains($0) }) { starts.insert(m) }
        i = j
    }
    return starts.sorted()
}

// MARK: Staerken je Szene

/// Kurve fuer ein Ziel: Steigung und Potenz (Absenken bezogen auf 600 nits, je Ziel umgerechnet -> dieselbe Abbildung in nits)
private func kurve(_ ziel: Double, _ w: Double, _ wd: Double) -> (Double, Double) {
    if ziel == 100 { return (1, 1 / (1 + 0.09 * wd)) }   // 100 nits: weder absenken noch strecken
    let p = (1 - 0.107 * w) / (1 + 0.05 * wd)
    return ((1 - 0.095 * w) * pow(pq(600) / pq(ziel), (1 - p) / p), p)
}
/// Streckung um x0, mit der v auf ziel kommt
private func streckung(_ v: Double, _ x0: Double, _ ziel: Double) -> Double { v > x0 * 1.5 ? log(pq(ziel) / pq(x0)) / log(pq(v) / pq(x0)) : 1 }

/// aehnliches Licht, hoechstens 20 s auseinander
private func aehnlich(_ p: DVSzene, _ q: DVSzene, _ fps: Double) -> Bool {
    abs(log((p.licht + 0.5) / (q.licht + 0.5))) < log(1.8) && Double(q.a - p.a) < 20 * fps
}
/// aehnliche Szenen (direkt oder uebernaechste) hoechstens `abstand` auseinander, laengere ziehen staerker
private func geglaettet(_ T: [DVSzene], _ werte: [Double], _ abstand: Double, _ genau: Double, fps: Double) -> [Double] {
    var w = werte
    for _ in 0..<400 {
        var groesste = 0.0
        for i in T.indices { for j in [i + 1, i + 2] where j < T.count && aehnlich(T[i], T[j], fps) {
            let e = w[i] - w[j]
            if abs(e) > abstand {
                let u = (abs(e) - abstand) * (e > 0 ? 1 : -1), g = Double(T[j].n) / Double(T[i].n + T[j].n)
                w[i] -= u * g; w[j] += u * (1 - g); groesste = max(groesste, abs(u))
            }
        } }
        if groesste < genau { break }
    }
    return w
}
/// Anteil der Absenkung nach der hellen Flaeche (Prozent des Bildes)
private func absenkung(_ flaeche: Double) -> Double { begrenzt((flaeche - 2) / 6) }

/// Setzt die Staerken aller Szenen; Rueckgabe: Absenkung je Bild (gleitend, wenn eine lange Einstellung erst spaeter hell wird)
func dvStaerken(_ T: [DVSzene], _ B: [Messbild], fps: Double) -> [Double] {
    // Aufhellen nach dem Licht der Szene und ihrer Umgebung, Absenken nach der hellen Flaeche
    let wd = T.indices.map { i -> Double in
        let u = T[max(0, i - 3)...min(T.count - 1, i + 3)].map { $0.log }.sorted(), k = u.count / 2
        return begrenzt((15 - exp(0.5 * T[i].log + 0.5 * (u.count % 2 == 1 ? u[k] : (u[k - 1] + u[k]) / 2))) / 9)
    }
    let w = geglaettet(T, T.map { absenkung($0.flaeche) }, 0.15, 0.005, fps: fps), hell = geglaettet(T, wd, 0.2, 0.005, fps: fps)
    for (i, s) in T.enumerated() { s.w = w[i] > 0.01 ? w[i] : 0; s.wd = hell[i] }
    let W = absenkungJeBild(T, B, fps: fps)
    bezugSetzen(T)
    streckungSetzen(T, fps: fps)
    return W
}

/// gleitend: 0 -> 1 in 4 s, fertig 0,5 s vor der hellen Stelle
private func absenkungJeBild(_ T: [DVSzene], _ B: [Messbild], fps: Double) -> [Double] {
    let rate = 1 / (4 * fps), voraus = Int(0.5 * fps)
    var W = [Double](repeating: 0, count: B.count)
    for (i, s) in T.enumerated() {
        var c = [Double](repeating: s.w, count: s.n)
        if s.w > 0.15 && Double(s.n) > 3 * fps {
            let roh = (0..<s.n).map { absenkung(B[s.a + $0].hell) }
            var z = (0..<s.n).map { j in min(s.w, roh[max(0, j - voraus)...min(s.n - 1, j + voraus)].max()!) }
            for (nb, j, k) in [(i - 1, 0, s.a - 1), (i + 1, s.n - 1, s.a + s.n)] where nb >= 0 && nb < T.count {
                if abs(log((B[s.a + j].licht + 0.5) / (B[k].licht + 0.5))) < log(1.8) { z[j] = max(z[j], min(s.w, T[nb].w - 0.15)) }
            }
            for j in stride(from: 1, to: s.n, by: 1) { z[j] = max(z[j], z[j - 1] - rate) }
            for j in stride(from: s.n - 2, through: 0, by: -1) { z[j] = max(z[j], z[j + 1] - rate) }
            if z.max()! - z.min()! > 0.1 { c = z; s.gleitend = true }
        }
        W.replaceSubrange(s.a..<(s.a + s.n), with: c)
    }
    return W
}

/// flache Szenen: hoechstens so viel Licht, wie dieser Film bei aehnlichem Bildlicht ueblich zeigt (Median der ~10 % aehnlichsten)
private func bezugSetzen(_ T: [DVSzene]) {
    let X = T.sorted { $0.log != $1.log ? $0.log < $1.log : $0.a < $1.a }, m = max(40, X.count / 10)
    for (i, s) in X.enumerated() {
        let von = max(0, min(i - m / 2, X.count - m))
        let q = X[von..<min(von + m, X.count)].sorted { $0.v < $1.v }
        var halb = 0, c = 0
        for x in q { halb += min(x.n, 240) }
        for x in q { s.bezug = x.v; c += min(x.n, 240); if 2 * c >= halb { break } }
    }
}

/// Streckung und Drehpunkt flacher Szenen
private func streckungSetzen(_ T: [DVSzene], fps: Double) {
    let ab = 135.0, bis = 300.0, hoechstens = 1.30
    let roh = T.map { s -> Double in
        s.x0 = max(s.licht, 3)
        let e = begrenzt(log(bis / max(s.v, 1)) / log(bis / ab)) * begrenzt((s.v - 10) / 20) * max(0, 1 - s.w / 0.3)
        if s.gleitend || e == 0 { return 1 }
        return max(1, min(streckung(s.v, s.x0, min(s.v * pow(2, e), max(s.v, s.bezug))), hoechstens))
    }
    let dreh = geglaettet(T, T.map { log($0.x0) }, 0.2, 0.004, fps: fps), k = geglaettet(T, roh, 0.04, 0.0008, fps: fps)
    for (i, s) in T.enumerated() {
        s.xx = exp(dreh[i]); s.k = k[i] > 1.01 && !s.gleitend ? k[i] : 1
        if s.v >= bis { s.k = min(s.k, 1) } else if s.v > s.xx * 1.5 { s.k = min(s.k, max(1, streckung(s.v, s.xx, max(bis, s.v)))) }
    }
    for _ in 0..<50 {   // neben einer kaum gestreckten aehnlichen Szene hoechstens 0,15 mehr
        var geaendert = false
        for i in T.indices { for j in [i + 1, i + 2] where j < T.count && aehnlich(T[i], T[j], fps) {
            for (a, b) in [(T[i], T[j]), (T[j], T[i])] where a.k > b.k + 0.15 + 1e-9 { a.k = b.k + 0.15; geaendert = true }
        } }
        if !geaendert { break }
    }
}

// MARK: Dolby-Vision-Daten

private let ZIELE: [(nits: Double, pq: Int, index: Int, saettigung: Double)] =
    [(100, 2081, 1, 0.06), (600, 2851, 27, 0.04), (1000, 3079, 48, 0.04), (2000, 3388, 37, 0.04)]

/// Steigung, Potenz, Saettigung je Ziel als 12-bit-Codes (2048 = unveraendert)
private func vorgaben(_ s: DVSzene, _ w: Double) -> [[Int]] {
    func code(_ x: Double) -> Int { min(max(pyRound(2048 + 4096 * (x - 1)), 0), 4095) }
    return ZIELE.map { z in
        var (b, p) = kurve(z.nits, w, s.wd)
        let M = pq(z.nits), k = s.k
        if k != 1 && z.nits > 100 {   // Streckung um den Drehpunkt in dieselbe Kurvenform einrechnen
            let y0 = M * pow(pq(s.xx) / M * b, p), g = pow(pow(M, 1 - p) * pow(b, p), k) * pow(y0, 1 - k)
            p *= k; b = pow(g / pow(M, 1 - p), 1 / p)
        }
        return [code(b), code(p), pyRound(2048 * (1 + z.saettigung * s.wd))]
    }
}

private func bloecke(_ v: [[Int]]) -> [JSON] {
    func werte(_ x: [Int]) -> JSON {
        ["trim_slope": x[0], "trim_offset": 2048, "trim_power": x[1], "trim_chroma_weight": 2048, "trim_saturation_gain": x[2], "ms_weight": 2048]
    }
    return zip(ZIELE, v).map { z, x in var b = werte(x); b["target_max_pq"] = z.pq; return ["Level2": b] }
        + zip(ZIELE, v).map { z, x in var b = werte(x); b["length"] = 10; b["target_display_index"] = z.index; return ["Level8": b] }
}

/// Szenen und Staerken aus der Messung -> (Szenen fuer dovi_tool, Protokolltext)
func dvAnpassung(_ B: [Messbild], deckel: Int, fps: Double) -> ([JSON], String) {
    let bilder = B.count, starts = dvSzenen(B)
    let T = zip(starts, Array(starts.dropFirst()) + [bilder]).map { DVSzene(B[$0..<$1]) }
    let W = dvStaerken(T, B, fps: fps)
    var shots: [JSON] = [], spitzen: [Int] = [], zeit = (hell: 0, ab: 0, flach: 0)
    for s in T {
        let mx = min(s.mx, deckel)
        spitzen.append(mx)
        // Level 1 nur in den Grenzen, die Dolby zulaesst (min <= 12, max >= 2081, Mittel >= 819); der Rest steht in Level 3
        let l1 = (min(s.mn, 12), max(mx, 2081)), av = pyRound(s.av), mittel = min(max(av, 819), l1.1 - 1)
        let ziel = max(pyRound(Double(av) + s.wd * max(0, 595 + 0.51 * Double(av) - Double(av))), mittel)
        func versatz(_ x: Int) -> Int { min(max(x + 2048, 0), 4095) }
        let level: [JSON] = [["Level1": ["min_pq": l1.0, "max_pq": l1.1, "avg_pq": mittel]],
                             ["Level3": ["min_pq_offset": versatz(s.mn - l1.0), "max_pq_offset": versatz(mx - l1.1), "avg_pq_offset": versatz(ziel - mittel)]]]
        let erstes = vorgaben(s, W[s.a])
        var shot: JSON = ["start": s.a, "duration": s.n, "metadata_blocks": level + bloecke(erstes)]
        if s.gleitend {
            shot["frame_edits"] = (1..<s.n).compactMap { j -> JSON? in
                let v = vorgaben(s, W[s.a + j])
                return v == erstes ? nil : ["edit_offset": j, "metadata_blocks": level + bloecke(v)]
            }
        }
        shots.append(shot)
        if s.wd > 0.05 { zeit.hell += s.n }
        if s.k > 1 { zeit.flach += s.n }
        zeit.ab += W[s.a..<(s.a + s.n)].filter { $0 > 0.05 }.count
    }
    func anteil(_ n: Int) -> String { f0(100 * Double(n) / Double(max(bilder, 1))) + " %" }
    return (shots, "\(T.count) Szenen (\(T.count - 1) gemessene Schnitte), \(spitzenText(spitzen)) (99,99-%-Wert, gedeckelt auf \(f0(pqNits(deckel))) nits); "
        + "angepasst: dunkel aufgehellt \(anteil(zeit.hell)), helle Flaechen gesenkt \(anteil(zeit.ab)), flach angehoben \(anteil(zeit.flach)) der Zeit")
}
