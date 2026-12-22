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

struct Messbild { let min: Int; let max: Int; let mittel: Double; let luma: Double; let d: [Double]; let p9999: Int }

func leseMessung(_ dateien: [String], _ bilder: Int) throws -> [Messbild] {
    var z: [Int: Messbild] = [:]
    for f in dateien {
        guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { throw VTFehler("Messdatei \(f) nicht lesbar", art: .intern) }
        for l in text.split(separator: "\n") {
            let p = l.split(separator: " ").map(String.init)
            guard p.count == 13, let i = Int(p[0]), let a = Int(p[1]), let b = Int(p[2]), let c = Double(p[3]), let d = Double(p[4]),
                  let q = Int(p[12]) else {
                throw VTFehler("Messdatei \(f): Zeile kaputt", art: .intern)
            }
            z[i] = Messbild(min: a, max: b, mittel: c, luma: d, d: p[5..<12].map { Double($0) ?? -1 }, p9999: q)
        }
    }
    if z.keys.sorted() != Array(0..<bilder) { throw VTFehler("Messung hat \(z.count) Bilder statt \(bilder) (oder Luecken)", art: .pruefung) }
    return (0..<bilder).map { z[$0]! }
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

/// Szenen bilden, Generator-JSON schreiben, dovi_tool generate -> (RPU-Pfad, Szenenzahl, Protokolltext)
func erzeugeRPU(_ B: [Messbild], _ m: Mastering, _ cll: (Int, Int)?, _ h10: [(Int, Int)]?, _ T: (String) -> String) throws -> (String, Int, String) {
    let bilder = B.count
    let gemessen = szenenSchnitte(B)
    var starts: [Int], spitzeVon: [Int: Int]? = nil, herkunft: String
    if let h10 = h10 {
        let h10Starts = h10.map { $0.0 }
        let extra = gemessen.filter { c in h10Starts.allSatisfy { abs(c - $0) >= SZENE_MIN } }
        starts = Array(Set(h10Starts).union(extra)).sorted()
        var sv: [Int: Int] = [:], k = 0
        for s in starts {   // Spitze der HDR10+-Szene, in der das Stueck liegt
            while k + 1 < h10.count && h10[k + 1].0 <= s { k += 1 }
            sv[s] = h10[k].1
        }
        spitzeVon = sv
        herkunft = "\(h10Starts.count) HDR10+-Szenen + \(extra.count) gemessene Schnitte"
    } else {
        starts = Array(Set([0] + gemessen)).sorted()
        herkunft = "\(gemessen.count) gemessene Schnitte"
    }
    let grenzen = starts + [bilder]
    let mMax = Double(m.max) ?? 1000, mMin = Double(m.min) ?? 0
    // Szenen-Spitze (seit 2026-12-10, gegen Dolbys echte Werte geprueft): 99,99-%-Wert statt hellstem Pixel,
    // gedeckelt auf den Hoechstwert, den der Film selbst angibt (Mastering-Spitze bzw. MaxCLL, der groessere)
    let deckel = pq12(max(mMax, Double(cll?.0 ?? 0)))
    var shots: [JSON] = [], spitzen: [Int] = []
    for (a, e) in zip(grenzen, grenzen.dropFirst()) {
        let s = B[a..<e]
        let mx = spitzeVon?[a] ?? min(s.map { $0.p9999 }.max()!, deckel)
        var summe = 0.0
        for x in s { summe += x.mittel }
        let l1: JSON = ["min_pq": s.map { $0.min }.min()!, "max_pq": mx, "avg_pq": pyRound(summe / Double(s.count))]
        shots.append(["start": a, "duration": e - a, "metadata_blocks": [["Level1": l1]]])
        spitzen.append(mx)
    }
    let neutral: JSON = ["trim_slope": 2048, "trim_offset": 2048, "trim_power": 2048, "trim_chroma_weight": 2048,
                         "trim_saturation_gain": 2048, "ms_weight": 2048]
    var bloecke: [JSON] = L2_ZIELE.map { z in var b = neutral; b["target_max_pq"] = z; return ["Level2": b] }
    bloecke.append(["Level9": ["length": 1, "source_primary_index": l9Index(m)]])
    let cfg: JSON = ["cm_version": "V40", "profile": "8.1", "length": bilder, "l1_avg_pq_cm_version": "V29",
                     "source_min_pq": pq12(mMin), "source_max_pq": pq12(mMax),
                     "level6": ["max_display_mastering_luminance": pyRound(mMax),
                                "min_display_mastering_luminance": pyRound(mMin * 10000),
                                "max_content_light_level": cll?.0 ?? 0, "max_frame_average_light_level": cll?.1 ?? 0],
                     "default_metadata_blocks": bloecke, "shots": shots]
    try JSONSerialization.data(withJSONObject: cfg).write(to: URL(fileURLWithPath: T("dv-erzeugt.json")))
    try lauf(["dovi_tool", "generate", "-j", T("dv-erzeugt.json"), "-o", T("rpu-erzeugt.bin")])
    let info = try lauf(["dovi_tool", "info", "-i", T("rpu-erzeugt.bin"), "-s"]).ausgabe
    func zahl(_ key: String) -> Int {
        for l in info.split(separator: "\n") where l.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(key) {
            return Int(l.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? 0
        }
        return 0
    }
    if zahl("frames") != bilder || zahl("scene/shot count") != shots.count {
        throw VTFehler("erzeugte RPU: \(zahl("frames")) Bilder / \(zahl("scene/shot count")) Szenen statt \(bilder) / \(shots.count)", art: .pruefung)
    }
    let sp = spitzen.sorted()
    var text = "\(shots.count) Szenen (\(herkunft)), Szenen-Spitze Median \(f0(pqNits(sp[sp.count / 2]))) nits, hoechste \(f0(pqNits(sp.last!))) nits"
    if spitzeVon == nil { text += " (99,99-%-Wert, gedeckelt auf \(f0(pqNits(deckel))) nits)" }
    return (T("rpu-erzeugt.bin"), shots.count, text)
}
