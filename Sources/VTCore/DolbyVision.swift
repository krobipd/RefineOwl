// Dolby Vision erzeugen: aus HDR10+ (Szenen + Spitzen) und/oder eigener Messung von vtenc.
// Szenenerkennung und L1-Regeln nach hdr-analyze (github.com/tinof/hdr-analyze, MIT).
import Foundation

let SZENE_SCHWELLE = 3.0, SZENE_FAKTOR = 16.0, SZENE_MIN = 12
let L2_ZIELE = [2081, 2851, 3079]   // PQ-Codes fuer 100, 600, 1000 nits

func pq12(_ nits: Double) -> Int {
    let y = max(nits, 0) / 10000.0
    let m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875
    return pyRound(pow((c1 + c2 * pow(y, m1)) / (1 + c3 * pow(y, m1)), m2) * 4095)
}

func pqNits(_ code: Int) -> Double {
    let m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875
    let e = pow(Double(code) / 4095.0, 1 / m2)
    return 10000 * pow(max(e - c1, 0) / (c2 - c3 * e), 1 / m1)
}

/// Messwerte eines Bilds (vtenc --messen): max-RGB in PQ12, d = Histogrammabstand zu 1..7 Bildern davor; licht/p999 in nits,
/// hell = Flaeche > 300 nits in %, pix/hist = Aenderung zum Vorbild, kante = beste Kantenaehnlichkeit ueber die Grenze vor dem Bild
struct Messbild {
    let min: Int; let max: Int; let mittel: Double; let luma: Double; let d: [Double]; let p9999: Int
    var licht = 0.0, p999 = 0.0, hell = 0.0, pix = 0.0, hist = 0.0, kante = 1.0
}

func leseMessung(_ dateien: [String], _ bilder: Int) throws -> [Messbild] {
    var z: [Int: Messbild] = [:], paare: [Int: [Double]] = [:]
    for f in dateien {
        guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { throw VTFehler("Messdatei \(f) nicht lesbar", art: .intern) }
        for l in text.split(separator: "\n") {
            let p = l.split(separator: " ").map(String.init)
            guard p.count == 23, let i = Int(p[0]), let a = Int(p[1]), let b = Int(p[2]), let c = Double(p[3]), let d = Double(p[4]),
                  let q = Int(p[12]), case let x = p[13..<23].compactMap({ Double($0) }), x.count == 10 else {
                throw VTFehler("Messdatei \(f): Zeile kaputt", art: .intern)
            }
            z[i] = Messbild(min: a, max: b, mittel: c, luma: d, d: p[5..<12].map { Double($0) ?? -1 }, p9999: q,
                            licht: x[0], p999: x[1], hell: x[2], pix: x[3], hist: x[4])
            paare[i] = Array(x[5...])
        }
    }
    if z.keys.sorted() != Array(0..<bilder) { throw VTFehler("Messung hat \(z.count) Bilder statt \(bilder) (oder Luecken)", art: .pruefung) }
    var B = (0..<bilder).map { z[$0]! }
    for i in 1..<Swift.max(bilder, 1) {   // bestes von 3x3 Bildpaaren ueber die Grenze vor Bild i
        var g = -1.0
        for b in i..<Swift.min(i + 3, bilder) { for a in Swift.max(0, i - 3)..<i { g = Swift.max(g, paare[b]![b - a - 1]) } }
        B[i].kante = g
    }
    return B
}

/// Schnitte nach hdr-analyze (Bild-Paare bis 4 davor/ab dem Bild, lokaler Pegel, Mindestlaenge 12)
func szenenSchnitte(_ B: [Messbild]) -> [Int] {
    let n = B.count
    var kand: [(Double, Int)] = []
    for i in 1..<max(n, 1) {
        var werte: [Double] = []
        for a in (i - 4)..<i {
            for b in i..<(i + 4) where a >= 0 && b < n && B[b].d[b - a - 1] >= 0 {
                werte.append(B[b].d[b - a - 1])
            }
        }
        guard let wert = werte.min() else { continue }
        var nachbarn: [Double] = []
        for j in Array((i - 13)..<(i - 1)) + Array((i + 2)..<(i + 14)) where j > 0 && j < n && B[j].d[0] >= 0 {
            nachbarn.append(B[j].d[0])
        }
        nachbarn.sort()
        var pegel = 0.0
        if !nachbarn.isEmpty {
            let m = nachbarn.count / 2
            pegel = nachbarn.count % 2 == 1 ? nachbarn[m] : (nachbarn[m - 1] + nachbarn[m]) / 2
        }
        if wert > SZENE_SCHWELLE && wert > SZENE_FAKTOR * pegel { kand.append((wert, i)) }
    }
    var cuts: [Int] = []
    // Reihenfolge: nach Wert, bei Gleichstand nach Bildnummer, beides absteigend
    for (_, i) in kand.sorted(by: { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 > $1.1 }) where cuts.allSatisfy({ abs(i - $0) >= SZENE_MIN }) {
        cuts.append(i)
    }
    return cuts.sorted()
}

/// HDR10+-JSON (hdr10plus_tool) -> [(Startbild, Spitze PQ12)] oder Grund
func hdr10plusSzenen(_ pfad: String, _ bilder: Int) throws -> ([(Int, Int)]?, String?) {
    let j = try jsonObjekt(try Data(contentsOf: URL(fileURLWithPath: pfad)))
    let frames = j.a("SceneInfo")
    let summ = j.o("SceneInfoSummary")
    var starts = (summ["SceneFirstFrameIndex"] as? [NSNumber] ?? []).map { $0.intValue }
    let laengen = summ["SceneFrameNumbers"] as? [NSNumber] ?? []
    if frames.count != bilder { return (nil, "HDR10+ hat \(frames.count) Bilder statt \(bilder)") }
    if starts.isEmpty || starts.count != laengen.count { return (nil, "HDR10+ ohne Szenenliste") }
    let erster = starts[0]
    starts = starts.map { $0 - erster }
    var erg: [(Int, Int)] = []
    for s in starts {
        if !(0 <= s && s < bilder) { return (nil, "HDR10+-Szene ausserhalb (\(s))") }
        let werte = (frames[s].o("LuminanceParameters").o("LuminanceDistributions")["DistributionValues"] as? [NSNumber] ?? []).map { $0.intValue }
        erg.append((s, pq12(Double(pyRound(Double(werte.max() ?? 0) / 10.0)))))
    }
    return (erg, nil)
}

func l9Index(_ m: Mastering) -> Int {
    let rx = Double(m.mkvChroma.split(separator: ",")[0]) ?? 0
    return rx > 0.69 ? 2 : rx > 0.66 ? 0 : 1   // BT.2020 (0,708) / DCI-P3 D65 (0,680) / BT.709 (0,640)
}

func spitzenText(_ spitzen: [Int]) -> String {
    let sp = spitzen.sorted()
    return "Szenen-Spitze Median \(f0(pqNits(sp[sp.count / 2]))) nits, hoechste \(f0(pqNits(sp.last!))) nits"
}

/// Film mit HDR10+: dessen Szenen und Spitzen, dazu die gemessenen Schnitte, die dort fehlen; keine Anpassung
func dvAusHDR10plus(_ B: [Messbild], _ h10: [(Int, Int)]) -> ([JSON], String) {
    let extra = szenenSchnitte(B).filter { c in h10.allSatisfy { abs(c - $0.0) >= SZENE_MIN } }
    let starts = Set(h10.map { $0.0 } + extra).sorted()
    var shots: [JSON] = [], spitzen: [Int] = [], k = 0
    for (a, e) in zip(starts, Array(starts.dropFirst()) + [B.count]) {
        while k + 1 < h10.count && h10[k + 1].0 <= a { k += 1 }   // HDR10+-Szene, in der das Stueck liegt
        let s = B[a..<e]
        let l1: JSON = ["min_pq": s.map { $0.min }.min()!, "max_pq": h10[k].1, "avg_pq": pyRound(s.reduce(0) { $0 + $1.mittel } / Double(s.count))]
        shots.append(["start": a, "duration": e - a, "metadata_blocks": [["Level1": l1]]])
        spitzen.append(h10[k].1)
    }
    return (shots, "\(shots.count) Szenen (\(h10.count) HDR10+-Szenen + \(extra.count) gemessene Schnitte), \(spitzenText(spitzen))")
}

/// Angaben fuer "dovi_tool generate" -> (JSON, Szenenzahl, Protokolltext)
func dvAngaben(_ B: [Messbild], _ m: Mastering, _ cll: (Int, Int)?, _ h10: [(Int, Int)]?, fps: Double) -> (JSON, Int, String) {
    let mMax = Double(m.max) ?? 1000, mMin = Double(m.min) ?? 0
    // Szenen-Spitze (seit 2026-12-10, gegen Dolbys echte Werte geprueft): 99,99-%-Wert statt hellstem Pixel,
    // gedeckelt auf den Hoechstwert, den der Film selbst angibt (Mastering-Spitze bzw. MaxCLL, der groessere)
    let (shots, text) = h10.map { dvAusHDR10plus(B, $0) } ?? dvAnpassung(B, deckel: pq12(max(mMax, Double(cll?.0 ?? 0))), fps: fps)
    var bloecke: [JSON] = [["Level9": ["length": 1, "source_primary_index": l9Index(m)]]]
    if h10 != nil {
        bloecke = L2_ZIELE.map { ["Level2": ["trim_slope": 2048, "trim_offset": 2048, "trim_power": 2048, "trim_chroma_weight": 2048,
                                            "trim_saturation_gain": 2048, "ms_weight": 2048, "target_max_pq": $0]] } + bloecke
    }
    let cfg: JSON = ["cm_version": "V40", "profile": "8.1", "length": B.count, "l1_avg_pq_cm_version": "V29",
                     "source_min_pq": pq12(mMin), "source_max_pq": pq12(mMax),
                     "level6": ["max_display_mastering_luminance": pyRound(mMax),
                                "min_display_mastering_luminance": pyRound(mMin * 10000),
                                "max_content_light_level": cll?.0 ?? 0, "max_frame_average_light_level": cll?.1 ?? 0],
                     "default_metadata_blocks": bloecke, "shots": shots]
    return (cfg, shots.count, text)
}

/// Angaben schreiben, dovi_tool generate, Bild- und Szenenzahl pruefen -> (RPU-Pfad, Szenenzahl, Protokolltext)
func erzeugeRPU(_ B: [Messbild], _ m: Mastering, _ cll: (Int, Int)?, _ h10: [(Int, Int)]?, fps: Double, _ T: (String) -> String) throws -> (String, Int, String) {
    let bilder = B.count
    let (cfg, szenen, text) = dvAngaben(B, m, cll, h10, fps: fps)
    try JSONSerialization.data(withJSONObject: cfg).write(to: URL(fileURLWithPath: T("dv-erzeugt.json")))
    try lauf(["dovi_tool", "generate", "-j", T("dv-erzeugt.json"), "-o", T("rpu-erzeugt.bin")])
    let info = try lauf(["dovi_tool", "info", "-i", T("rpu-erzeugt.bin"), "-s"]).ausgabe
    func zahl(_ key: String) -> Int {
        for l in info.split(separator: "\n") where l.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(key) {
            return Int(l.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? 0
        }
        return 0
    }
    if zahl("frames") != bilder || zahl("scene/shot count") != szenen {
        throw VTFehler("erzeugte RPU: \(zahl("frames")) Bilder / \(zahl("scene/shot count")) Szenen statt \(bilder) / \(szenen)", art: .pruefung)
    }
    return (T("rpu-erzeugt.bin"), szenen, text)
}
