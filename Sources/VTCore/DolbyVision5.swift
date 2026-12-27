// Dolby Vision Profil 5: das Bild liegt im eigenen Farbraum von Dolby (IPT-PQ-c2, voller Bereich) und ist ohne die Kurven in den
// Dolby-Vision-Daten gruen/lila. Hier: Kurven je Bild auslesen, fuer vtenc ablegen (--dv5, dort rechnet die Grafikeinheit den Film
// um) und einzelne Bilder fuer Analyse und Vorschau umrechnen. Ergebnis der Umrechnung ist HDR10 (BT.2020, PQ); die
// Dolby-Vision-Daten selbst wandelt dovi_tool (Modus 3) nach Profil 8.1.
// Rechenweg (ETSI GS CCM 001; Reihenfolge wie libplacebo): Kurven -> minus Versatz x Matrix 1 -> PQ aufloesen -> Matrix 2 (LMS)
// -> BT.2020 -> PQ. vtenc rechnet dasselbe in Metal; die Lage der Werte in `w` ist die Schnittstelle zwischen beiden.
import Foundation

/// Umrechnungswerte eines Bilds. `w`: [0..<9] Matrix 1, [9..<12] Versatz, [12..<21] Matrix 2 x LMS->BT.2020, danach je Komponente 194 Werte:
/// Zahl der Stuecke, 9 Grenzen, 8 x 23 (Art 0 = Polynom: 3 Koeffizienten; Art 1...3 = MMR dieser Ordnung: Konstante + 21).
struct DV5Kurven: Equatable {
    static let laenge = 21 + 3 * 194
    /// LMS (BT.2020-Weiss) -> BT.2020 linear, Zeilensummen 1
    static let lmsNachRGB: [Double] = [3.06441879, -2.16597676, 0.10155818, -0.65612108, 1.78554118, -0.12943749, 0.01736321, -0.04725154, 1.03004253]
    let w: [Float]

    /// ein Bild aus `dovi_tool export -d all=`
    init(_ j: JSON) throws {
        func kaputt(_ s: String) -> VTFehler { VTFehler("Dolby Vision Profil 5: \(s)", art: .programm, programm: "dovi_tool") }
        if j.i("dovi_profile") != 5 { throw kaputt("Bild mit Profil \(j.i("dovi_profile"))") }
        let kopf = j.o("header"), dm = j.o("vdr_dm_data"), kurven = j.o("rpu_data_mapping").a("curves")
        let nenner = Double(sign: .plus, exponent: kopf.i("coefficient_log2_denom"), significand: 1)
        if kurven.count != 3 || dm.isEmpty { throw kaputt("Bild ohne Kurven") }
        if kopf.i("coefficient_data_type") != 0 || kopf.i("bl_bit_depth_minus8") != 2 { throw kaputt("unbekannte Zahlenform") }
        let m = (0..<9).map { Double(dm.i("ycc_to_rgb_coef\($0)")) / 8192 }, l = (0..<9).map { Double(dm.i("rgb_to_lms_coef\($0)")) / 16384 }
        if m.allSatisfy({ $0 == 0 }) || l.allSatisfy({ $0 == 0 }) { throw kaputt("Bild ohne Farbmatrix") }
        var erg = m + (0..<3).map { Double(dm.i("ycc_to_rgb_offset\($0)")) / 268435456 }
        for z in 0..<3 { for s in 0..<3 { erg.append((0..<3).reduce(0) { $0 + Self.lmsNachRGB[z * 3 + $1] * l[$1 * 3 + s] }) } }
        for k in kurven {
            var stelle = 0
            let grenzen = (k["pivots"] as? [NSNumber] ?? []).map { n -> Double in stelle += n.intValue; return Double(stelle) / 1023 }   // Abstaende
            let n = grenzen.count - 1
            if n < 1 || n > 8 { throw kaputt("\(n) Kurvenstuecke") }
            func zahlen(_ x: Any?) -> [Double] { (x as? [NSNumber] ?? []).map { $0.doubleValue } }
            /// ganze Zahl + Bruchteil
            func summe(_ a: Any?, _ b: Any?) -> [Double] { zip(zahlen(a), zahlen(b)).map { $0 + $1 / nenner } }
            var teil = [Double(n)] + grenzen + [Double](repeating: 0, count: 9 - grenzen.count)
            for i in 0..<n {
                var stueck: [Double]
                if k.s("mapping_idc") == "Polynomial" {
                    if (k["linear_interp_flag"] as? [Bool])?[safe: i] == true { throw kaputt("unbekannte Kurvenart") }
                    let c = summe((k["poly_coef_int"] as? [Any])?[safe: i], (k["poly_coef"] as? [Any])?[safe: i])
                    if c.count < 2 || c.count > 3 { throw kaputt("Polynom mit \(c.count) Werten") }
                    stueck = [0] + c
                } else if k.s("mapping_idc") == "MMR" {
                    let a = (k["mmr_coef_int"] as? [[Any]])?[safe: i] ?? [], b = (k["mmr_coef"] as? [[Any]])?[safe: i] ?? []
                    let konstante = summe((k["mmr_constant_int"] as? [Any])?[safe: i].map { [$0] }, (k["mmr_constant"] as? [Any])?[safe: i].map { [$0] })
                    let c = zip(a, b).flatMap { summe($0, $1) }
                    if konstante.count != 1 || a.isEmpty || a.count > 3 || c.count != a.count * 7 { throw kaputt("MMR mit \(c.count) Werten") }
                    stueck = [Double(a.count)] + konstante + c
                } else { throw kaputt("unbekannte Kurvenart \(k.s("mapping_idc") ?? "-")") }
                teil += stueck + [Double](repeating: 0, count: 23 - stueck.count)
            }
            erg += teil + [Double](repeating: 0, count: 194 - teil.count)
        }
        w = erg.map { Float($0) }
    }

    /// Kurve einer Komponente auf die Rohwerte (0...1) eines Bildpunkts
    func kurve(_ c: Int, _ roh: (Double, Double, Double)) -> Double {
        let b = 21 + c * 194, n = Int(w[b])
        let x = min(max(c == 0 ? roh.0 : c == 1 ? roh.1 : roh.2, Double(w[b + 1])), Double(w[b + 1 + n]))
        var i = 0
        while i < n - 1 && x >= Double(w[b + 2 + i]) { i += 1 }
        let p = b + 10 + i * 23, art = Int(w[p])
        func k(_ o: Int) -> Double { Double(w[p + o]) }
        var s = k(1)
        if art == 0 { s += (k(2) + k(3) * x) * x } else {
            let (y, u, v) = roh, t = [y, u, v, y * u, y * v, u * v, y * u * v]
            for o in 0..<art { for q in 0..<7 { s += k(2 + o * 7 + q) * pow(t[q], Double(o + 1)) } }
        }
        return min(max(s, 0), 1)
    }

    /// Bildpunkt (Rohwerte 0...1) -> R'G'B' in BT.2020, PQ
    func rgb(_ roh: (Double, Double, Double)) -> (Double, Double, Double) {
        let s = (kurve(0, roh) - Double(w[9]), kurve(1, roh) - Double(w[10]), kurve(2, roh) - Double(w[11]))
        func mal(_ o: Int, _ v: (Double, Double, Double)) -> Double { Double(w[o]) * v.0 + Double(w[o + 1]) * v.1 + Double(w[o + 2]) * v.2 }
        let l = (pqLinear(mal(0, s)), pqLinear(mal(3, s)), pqLinear(mal(6, s)))
        return (pqKurve(mal(12, l)), pqKurve(mal(15, l)), pqKurve(mal(18, l)))
    }

    /// Helligkeit eines grauen Bildpunkts als 10-bit-Wert im ueblichen Bereich (64...940) fuer jeden der 1024 Rohwerte
    var helligkeit: [UInt16] { (0..<1024).map { UInt16((64 + 876 * kurve(0, (Double($0) / 1023, 0.5, 0.5))).rounded()) } }
}

private func pqLinear(_ x: Double) -> Double {
    let p = pow(max(x, 0), 1 / 78.84375)
    return pow(max(p - 0.8359375, 0) / (18.8515625 - 18.6875 * p), 1 / 0.1593017578125)
}
private func pqKurve(_ y: Double) -> Double {
    let p = pow(min(max(y, 0), 1), 0.1593017578125)
    return pow((0.8359375 + 18.8515625 * p) / (1 + 18.6875 * p), 78.84375)
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// Bilder aus `dovi_tool export` der Reihe nach (eine JSON-Liste, rund 3,5 KB je Bild - bei einem Film mehrere 100 MB, darum nie als Ganzes)
func jedesRPUBild(_ pfad: String, _ tu: (JSON) throws -> Void) throws {
    let d = try Data(contentsOf: URL(fileURLWithPath: pfad), options: .alwaysMapped)
    try d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        guard let basis = b.baseAddress else { return }
        var tiefe = 0, anfang = 0, inText = false, i = 0
        while i < b.count {
            let c = b[i]
            if inText { if c == 0x5C { i += 1 } else if c == 0x22 { inText = false } }
            else if c == 0x22 { inText = true }
            else if c == 0x7B { if tiefe == 0 { anfang = i }; tiefe += 1 }
            else if c == 0x7D {
                tiefe -= 1
                if tiefe == 0 {
                    try autoreleasepool {
                        try Abbruch.aktuell.pruefe()
                        try tu(try jsonObjekt(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: basis + anfang), count: i + 1 - anfang, deallocator: .none)))
                    }
                }
            }
            i += 1
        }
    }
}

/// Kurven aller Bilder fuer vtenc --dv5: Kopf (Kennung, Bilder, Abschnitte, Werte je Abschnitt als Int32), dann je Abschnitt gleicher Kurven die
/// Nummer des ersten Bilds (Int32, Anzeigereihenfolge) und die Werte (Float32). Liefert (Bilder, Abschnitte).
func schreibeDV5(_ rpu: String, _ ziel: String, json: String) throws -> (Int, Int) {
    defer { try? FileManager.default.removeItem(atPath: json) }
    try lauf(["dovi_tool", "export", "-i", rpu, "-d", "all=" + json])
    var bilder = 0, stuecke = 0, vorher: DV5Kurven?, aus = Data()
    func int(_ x: Int) { withUnsafeBytes(of: Int32(x).littleEndian) { aus.append(contentsOf: $0) } }
    try jedesRPUBild(json) { j in
        let k = try DV5Kurven(j)
        if k != vorher { int(bilder); k.w.withUnsafeBytes { aus.append(contentsOf: $0) }; stuecke += 1; vorher = k }
        bilder += 1
    }
    if bilder == 0 { throw VTFehler("Dolby Vision Profil 5: keine Bilder im Export", art: .programm, programm: "dovi_tool") }
    let koerper = aus; aus = Data()
    int(0x35564452); int(bilder); int(stuecke); int(DV5Kurven.laenge)
    try (aus + koerper).write(to: URL(fileURLWithPath: ziel))
    return (bilder, stuecke)
}

/// Kurze Stuecke der Quelle (ab dem Schluesselbild vor einer Stelle) als lokale Dateien samt ihren Dolby-Vision-Daten: fuer Kennung und HDR10-Werte,
/// Balkensuche, Rauschmessung und Vorschau. Jede Stelle wird nur einmal von der Quelle gelesen. Der Ordner verschwindet mit dem Objekt.
final class DV5Probe {
    struct Stueck { let datei: String; let rpu: [JSON] }
    private let src: String, ordner: String
    private var stuecke: [String: Stueck?] = [:]

    init(_ src: String, zwischen: String) throws {
        self.src = src
        ordner = (zwischen as NSString).appendingPathComponent("analyse-" + String(UUID().uuidString.prefix(8)))
        try FileManager.default.createDirectory(atPath: ordner, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(atPath: ordner) }

    /// nil = an dieser Stelle kein lesbares Stueck (Speicherfehler der Quelle werfen wie bei jeder Messstelle)
    func stueck(_ zeit: String, bilder: Int, was: String) throws -> Stueck? {
        if let s = stuecke[zeit] { return s }
        let n = (ordner as NSString).appendingPathComponent("\(stuecke.count)")
        let r = try lauf(["ffmpeg", "-v", "error", "-nostdin", "-y", "-ss", zeit, "-i", src, "-map", "0:v:0", "-frames:v", String(bilder), "-c", "copy",
                          "-bsf:v", "hevc_mp4toannexb", "-f", "hevc", n + ".hevc"], pruefen: false)
        try pruefeMessstelle(r, was)
        var erg: Stueck?
        if r.status == 0 && Platz.groesse(n + ".hevc") > 0,
           try lauf(["dovi_tool", "extract-rpu", n + ".hevc", "-o", n + ".bin"], pruefen: false).status == 0,
           try lauf(["dovi_tool", "export", "-i", n + ".bin", "-d", "all=" + n + ".json"], pruefen: false).status == 0 {
            var rpu: [JSON] = []
            try jedesRPUBild(n + ".json") { rpu.append($0) }
            if !rpu.isEmpty { erg = Stueck(datei: n + ".hevc", rpu: rpu) }
        }
        stuecke[zeit] = .some(erg)
        return erg
    }

    /// Stueck an einer Messstelle: 24 Bilder und die Kurven ihres mittleren Bilds (`vomEnde` = wie viele Bilder danach noch kommen)
    func messstelle(_ zeit: String, _ was: String) throws -> (datei: String, helligkeit: [UInt16], vomEnde: Int)? {
        guard let s = try stueck(zeit, bilder: 24, was: was) else { return nil }
        let i = s.rpu.count / 2
        return (s.datei, try DV5Kurven(s.rpu[i]).helligkeit, s.rpu.count - 1 - i)
    }

    /// HDR10-Werte aus den Dolby-Vision-Daten (L6, sonst die Grenzen der Quelle; Farbraum des Masters aus L9) in der Form von ffprobe
    static func hdr10Angaben(_ rpu: JSON) -> [JSON] {
        let dm = rpu.o("vdr_dm_data")
        let bloecke = dm.o("cmv29_metadata").a("ext_metadata_blocks") + dm.o("cmv40_metadata").a("ext_metadata_blocks")
        let l6 = bloecke.compactMap { $0["Level6"] as? JSON }.first ?? [:], l9 = bloecke.compactMap { $0["Level9"] as? JSON }.first
        var maxN = l6.i("max_display_mastering_luminance"), minN = l6.i("min_display_mastering_luminance")
        if maxN == 0 { maxN = pyRound(pqNits(dm.i("source_max_pq"))); minN = pyRound(pqNits(dm.i("source_min_pq")) * 10000) }
        // Dolby-Master liegen in DCI-P3 D65, solange L9 nichts anderes nennt (1 = BT.709, 2 = BT.2020)
        let p: [Int]
        switch l9?.i("source_primary_index") ?? 0 {
        case 1: p = [32000, 16500, 15000, 30000, 7500, 3000]
        case 2: p = [35400, 14600, 8500, 39850, 6550, 2300]
        default: p = [34000, 16000, 13250, 34500, 7500, 3000]
        }
        var md: JSON = ["side_data_type": "Mastering display metadata", "white_point_x": "15635/50000", "white_point_y": "16450/50000",
                        "max_luminance": "\(maxN * 10000)/10000", "min_luminance": "\(minN)/10000"]
        for (k, v) in zip(["red_x", "red_y", "green_x", "green_y", "blue_x", "blue_y"], p) { md[k] = "\(v)/50000" }
        return [md, ["side_data_type": "Content light level metadata", "max_content": l6.i("max_content_light_level"), "max_average": l6.i("max_frame_average_light_level")]]
    }
}

/// Helligkeits-Rohwerte (10 bit) eines Bilds im Ausschnitt. Gezaehlt wird vom Ende: am Anfang eines Stuecks fehlen dem Dekoder Bilder, die sich auf
/// Bilder davor beziehen (offene Bildgruppe), ihre Dolby-Vision-Daten sind aber da.
func dv5Helligkeit(_ datei: String, _ vomEnde: Int, _ w: Int, _ h: Int, _ x: Int, _ y: Int) throws -> Data? {
    let r = try lauf(["ffmpeg", "-v", "error", "-nostdin", "-threads", "4", "-i", datei, "-map", "0:v:0", "-fps_mode", "passthrough",
                      "-vf", "crop=\(w):\(h):\(x):\(y),extractplanes=y,format=gray10le", "-f", "rawvideo", "-"], pruefen: false)
    let n = w * h * 2, bilder = r.daten.count / n
    if r.status != 0 || bilder <= vomEnde || r.daten.count % n != 0 { return nil }
    let a = (bilder - 1 - vomEnde) * n
    return r.daten.subdata(in: a..<(a + n))
}

/// Vorschaubild eines Films mit Dolby Vision Profil 5: R'G'B' 16 bit (BT.2020, PQ), w x h
public func dv5Vorschau(_ src: String, zeit: String, w: Int, h: Int, zwischen: String) -> Data? {
    guard let probe = try? DV5Probe(src, zwischen: zwischen), let s = try? probe.stueck(zeit, bilder: 1, was: "Vorschau"), let k = try? DV5Kurven(s.rpu[0]),
          let r = try? lauf(["ffmpeg", "-v", "error", "-nostdin", "-threads", "4", "-i", s.datei, "-frames:v", "1", "-vf",
                             "scale=\(w):\(h):flags=bicubic:in_range=pc:out_range=pc,format=yuv444p10le", "-f", "rawvideo", "-"], pruefen: false),
          r.status == 0, r.daten.count == w * h * 6 else { return nil }
    var aus = [UInt16](repeating: 0, count: w * h * 3)
    r.daten.withUnsafeBytes { (ein: UnsafeRawBufferPointer) in
        let e = ein.bindMemory(to: UInt16.self)
        aus.withUnsafeMutableBufferPointer { a in
            nonisolated(unsafe) let a = a, e = e
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for i in (y * w)..<((y + 1) * w) {
                    let c = k.rgb((Double(e[i]) / 1023, Double(e[w * h + i]) / 1023, Double(e[2 * w * h + i]) / 1023))
                    a[i * 3] = UInt16(c.0 * 65535 + 0.5); a[i * 3 + 1] = UInt16(c.1 * 65535 + 0.5); a[i * 3 + 2] = UInt16(c.2 * 65535 + 0.5)
                }
            }
        }
    }
    return aus.withUnsafeBytes { Data($0) }
}
