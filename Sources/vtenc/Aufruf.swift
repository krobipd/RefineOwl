// vtenc: die Angaben des Aufrufs, einmal gelesen und geprueft, danach unveraenderlich.
// vtenc — Kern von RefineOwl (macOS 26+, Apple Silicon)
// Hardware-Dekodieren (AVAssetReader, '&xv0') -> Apple VideoToolbox Temporal Noise Filter -> Hardware-HEVC-Main10
// (VTCompressionSession, Einstellungen wie HandBrake 1.11 encvt.c bei Preset "quality") -> MOV je Abschnitt.
// Aufruf: vtenc --in video.mov --out enc.mov [--staerke 0.55] [--qualitaet 0.68] [--chroma topleft|left] [--fps 24000/1001]
//               [--master Gx,Gy,Bx,By,Rx,Ry,Wx,Wy,Lmax,Lmin]  (ST 2086, Einheiten 0,00002 bzw. 0,0001 cd/m2)
//               [--cll MaxCLL,MaxFALL] [--segmente N] [--crop L:R:T:B] [--farbe pq|hlg|sdr] [--sdrfarbe Primaries,Matrix]
// --segmente N: der Film wird in N Abschnitte geteilt, die GLEICHZEITIG laufen (eigene Leser/Filter/Encoder). Am Rand
//   liest jeder Abschnitt die Nachbarbilder als Filter-Referenz mit, kodiert aber nur seine eigenen Bilder -> nahtlos.
//   Ausgabe dann <out ohne .mov>.teil<k>.mov (k = 1..N), die der Aufrufer in dieser Reihenfolge aneinanderhaengt.
//   Gemessen M4 (2026-12-07): 1 Abschnitt 29,6 fps, 2 -> 36,5 fps zusammen, 3 -> 37,2 (Video-Block voll).
// --staerke 0 = ohne Filter (nur Diagnose). Fortschritt auf stderr, Ergebniszeile "ERGEBNIS ..." auf stdout.
// WICHTIG: Filter nur mit process(parameters:completionHandler:) aufrufen - die Swift-async-Variante kehrt zu frueh
// zurueck (falsche Bilder, Absturz bei Staerke 1,0; gemessen 2026-12-04).
// --crop L:R:T:B (Pixel): schwarze Balken VOR dem Filter wegschneiden. Apples Pixel-Umrechner (VTPixelTransferSession,
//   ScalingMode CropSourceToCleanAperture) kopiert den markierten Ausschnitt 1:1 in ein kleineres '&xv0'-Bild - kein
//   Skalieren. (ffmpeg hevc_metadata-Crop half nicht: Apples Dekoder richtet sich nach dem MOV-Container, 2026-12-07.)
// Bildgroesse kommt aus dem ersten dekodierten Bild.
// --messen <pfad> (nur PQ): misst jedes kodierte Bild NACH dem Filter auf der Grafikeinheit (Metal) fuer Dolby Vision
//   aus HDR10/HDR10+: max-RGB-Spitze/-Minimum/-Mittel (PQ, 12 bit), Luma-Mittel und Szenen-Abstaende (symmetrisches
//   Chi-Quadrat der 256-Bin-Luma-Histogramme zu den 7 Vorgaengern; Aufteilung und Rechenweg nach hdr-analyze, MIT).
//   Je Abschnitt eine Datei <pfad>.teil<k>, Zeile: index min max mittel_maxrgb mittel_luma d1..d7 p9999 (-1 = kein Vorgaenger;
//   p9999 = 99,99-%-Wert der max-RGB-Helligkeit, seit 2026-12-10 fuer die DV-Szenen-Spitze).
//   Danach zehn Zusatzwerte fuer die Dolby-Vision-Anpassung (Zusatzmesser): licht p999 hell pix hist kante1..kante5.
//   Gemessen M4 (07.12.): kein Tempoverlust (Filter-Block bleibt die Grenze), ~4,5 ms/Bild auf der GPU, CPU +1 %;
//   halbe Messgroesse war nicht schneller -> volle Aufloesung. Ungefiltert gleiche Werte wie hdr-analyze 0.9.0.
import Foundation
import CoreVideo

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
func fail(_ s: String) -> Never { log("FEHLER: " + s); exit(2) }

/// Bildformat der ganzen Strecke
let fmt: OSType = kCVPixelFormatType_Lossless_420YpCbCr10PackedBiPlanarVideoRange   // '&xv0'

struct Zuschnitt: Sendable {
    var l = 0, r = 0, t = 0, b = 0
    var noetig: Bool { l + r + t + b > 0 }
}

/// Farbkennungen (CoreVideo-Namen) fuer Encoder und umgerechnete Bilder
struct Farbkennung: Sendable { let primaer, kurve, matrix: String }

struct Aufruf: Sendable {
    let ein, aus: String
    let staerke: Float, qualitaet: Double, segmente: Int
    let master: Data?, cll: Data?
    let chroma: String
    /// pq (HDR10/Dolby Vision, Standard) | hlg | sdr (BT.709). 8-bit-Quellen kommen vom Dekoder ebenfalls als
    /// 10 bit ('&xv0') und werden wie bei HandBrakes "H.265 10-bit" als Main10 kodiert.
    let farbe: Farbkennung
    let fps: Double?
    let zuschnitt: Zuschnitt
    /// --fortschritt 1 (App, 07.12.): zusaetzlich jede Sekunde "FORTSCHRITT <bilder> <gesamt> <fps>" auf stderr; dafuer wird
    /// die Bildtabelle auch bei einem Abschnitt gelesen.
    let fortschritt: Bool
    /// --bereich START:DAUER (Sekunden, App 1.0.2): nur dieser Zeitbereich - fuer die einmalige Tempo-Messung je Mac. Liest nur
    /// den Bereich (kein Schneiden -> keine Probleme mit offenen Bildgruppen).
    /// ERGEBNIS hat dann zusaetzlich fps_mitte (Tempo zwischen 20 und 80 % der Bilder, ohne Anlauf/Auslauf der Abschnitte).
    let bereich: (start: Double, dauer: Double)?
    /// --bildpunkt H:V: Seitenverhaeltnis der Bildpunkte, wenn sie nicht quadratisch sind (z. B. 64:45 bei DVD-Material)
    let bildpunkt: (h: Int, v: Int)?
    /// --dv5 <datei>: Quelle in Dolby Vision Profil 5 (Farbraum von Dolby, voller Bereich) - jedes Bild wird vor dem Filter auf der
    /// Grafikeinheit nach HDR10 umgerechnet. Der Dekoder liefert dann den vollen Bereich unkomprimiert (keine Rundung auf den begrenzten
    /// Bereich, von Metal lesbar).
    let dv5: String?
    let messen: String?
    /// --zeiten <datei>: die echten Zeitpunkte aller Bilder fuer mkvmerge (timestamp format v2, Millisekunden)
    let zeiten: String?
    /// --versatz <s>: so viel spaeter als der Ton beginnt das Video (die Eingabe selbst beginnt bei 0)
    let versatz: Double
    let diagnose: Bool

    var filtern: Bool { staerke > 0 }

    init(_ argumente: [String]) {
        var o: [String: String] = [:]
        var rest = argumente.makeIterator()
        while let a = rest.next() {
            guard a.hasPrefix("--") else { fail("unbekanntes Argument \(a)") }
            o[String(a.dropFirst(2))] = rest.next() ?? ""
        }
        func wert(_ name: String) -> String? { o[name].flatMap { $0.isEmpty ? nil : $0 } }
        guard let ein = o["in"], let aus = o["out"] else {
            fail("Aufruf: vtenc --in video.mov --out enc.mov [--staerke 0.55] [--qualitaet 0.68] [--segmente N] [--master ...] [--cll ...]")
        }
        self.ein = ein; self.aus = aus
        staerke = Float(o["staerke"] ?? "0.55") ?? 0.55
        qualitaet = Double(o["qualitaet"] ?? "0.68") ?? 0.68
        segmente = max(1, Int(o["segmente"] ?? "1") ?? 1)
        master = wert("master").map { m in
            let v = m.split(separator: ",").map { UInt64($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            guard v.count == 10 else { fail("--master braucht 10 Werte") }
            return Self.bigEndian(v[0..<8].map { ($0, 2) } + [(v[8], 4), (v[9], 4)])
        }
        cll = wert("cll").map { c in
            let v = c.split(separator: ",").map { UInt64($0) ?? 0 }
            guard v.count == 2 else { fail("--cll braucht 2 Werte") }
            return Self.bigEndian([(v[0], 2), (v[1], 2)])
        }
        chroma = (o["chroma"] == "left" ? kCVImageBufferChromaLocation_Left : kCVImageBufferChromaLocation_TopLeft) as String
        let art = o["farbe"] ?? "pq"
        farbe = Self.kennung(art, o["sdrfarbe"] ?? "1,1")
        fps = wert("fps").flatMap { f in   // genaue Bildrate der Quelle, z. B. 24000/1001 (die MOV-Angabe kann abweichen)
            let p = f.split(separator: "/").compactMap { Double($0) }
            return p.count == 2 && p[1] > 0 ? p[0] / p[1] : p.count == 1 ? p[0] : nil
        }
        zuschnitt = wert("crop").map { c in
            let v = c.split(separator: ":").map { Int($0) ?? -1 }
            guard v.count == 4, v.allSatisfy({ $0 >= 0 && $0 % 2 == 0 }) else { fail("--crop braucht L:R:T:B (gerade Pixel)") }
            return Zuschnitt(l: v[0], r: v[1], t: v[2], b: v[3])
        } ?? Zuschnitt()
        fortschritt = o["fortschritt"] != nil
        bereich = wert("bereich").map { b in
            let t = b.split(separator: ":").compactMap { Double($0) }
            guard t.count == 2, t[0] >= 0, t[1] > 0 else { fail("--bereich braucht START:DAUER in Sekunden") }
            return (t[0], t[1])
        }
        let punkt = (o["bildpunkt"] ?? "").split(separator: ":").compactMap { Int($0) }
        bildpunkt = punkt.count == 2 && punkt[0] > 0 && punkt[1] > 0 ? (punkt[0], punkt[1]) : nil
        dv5 = wert("dv5"); messen = wert("messen"); zeiten = wert("zeiten")
        versatz = Double(o["versatz"] ?? "0") ?? 0
        diagnose = o["diagnose"] != nil
        if messen != nil && art != "pq" { fail("--messen nur bei PQ") }
        if dv5 != nil && art != "pq" { fail("--dv5 nur mit --farbe pq") }
    }

    private static func bigEndian(_ werte: [(UInt64, Int)]) -> Data {   // (Wert, Bytes)
        var d = Data()
        for (v, n) in werte { for k in stride(from: n - 1, through: 0, by: -1) { d.append(UInt8((v >> UInt64(8 * k)) & 0xff)) } }
        return d
    }

    /// --sdrfarbe P,M (nur sdr): Farbkennung der Quelle nach H.273 - P 1 = BT.709, 5 = BT.601 PAL, 6 = BT.601 NTSC; M 1 = BT.709,
    ///   6 = BT.601. Die Bildwerte bleiben unveraendert, also muss die Kennung der Quelle mitgehen (21.12.: BT.601 hiess BT.709).
    private static func kennung(_ art: String, _ sdr: String) -> Farbkennung {
        func k(_ p: CFString, _ t: CFString, _ m: CFString) -> Farbkennung { Farbkennung(primaer: p as String, kurve: t as String, matrix: m as String) }
        switch art {
        case "pq": return k(kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVImageBufferYCbCrMatrix_ITU_R_2020)
        case "hlg": return k(kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_ITU_R_2100_HLG, kCVImageBufferYCbCrMatrix_ITU_R_2020)
        case "sdr":
            let s = sdr.split(separator: ",").map { Int($0) ?? 0 }
            guard s.count == 2, [1, 5, 6].contains(s[0]), [1, 6].contains(s[1]) else { fail("--sdrfarbe braucht Primaries,Matrix (1|5|6,1|6)") }
            return k(s[0] == 5 ? kCVImageBufferColorPrimaries_EBU_3213 : s[0] == 6 ? kCVImageBufferColorPrimaries_SMPTE_C : kCVImageBufferColorPrimaries_ITU_R_709_2,
                     kCVImageBufferTransferFunction_ITU_R_709_2,
                     s[1] == 6 ? kCVImageBufferYCbCrMatrix_ITU_R_601_4 : kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        default: fail("--farbe muss pq, hlg oder sdr sein")
        }
    }
}
