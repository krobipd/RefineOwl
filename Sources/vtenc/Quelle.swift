// vtenc: die Quelle - Spur, Bildgroesse, Zuschnitt, Zeitpunkte aller Bilder - und ihre Aufteilung in Abschnitte.
import Foundation
import AVFoundation
import CoreVideo
import CoreMedia

/// ein Bild samt Zeitangaben, dekodiert oder kodiert
typealias Paket = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
extension Paket {
    /// Das dekodierte Bild. Es gehoert dem Abschnitt, der es gelesen hat; kein anderer bekommt es zu sehen.
    var bildpuffer: CVPixelBuffer? {
        withUnsafeSampleBuffer { nonisolated(unsafe) let b = CMSampleBufferGetImageBuffer($0); return b }
    }
}

struct Quelle: Sendable {
    let asset: AVURLAsset
    private let spurID: CMPersistentTrackID   // Spuren selbst darf man nicht zwischen den Abschnitten teilen
    let fps: Double
    /// dekodiert
    let quellW, quellH: Int
    /// verarbeitet und kodiert (nach dem Zuschnitt)
    let w, h: Int
    let zuschnitt: Zuschnitt
    let dv5: DV5Datei?
    let leseFormat: OSType
    /// Beginnt das Video spaeter als die Datei (gesehen: 1 ms nach dem Ton), steht am Anfang der Schnittliste eine Luecke. Der Leser fuellt
    /// sie mit einem Bild bei 0, das nicht zum Film gehoert; Bilder vor diesem Zeitpunkt sind also keine (gemessen 30.12.2026).
    let anfang: CMTime
    /// Bild-Zeitstempel in Anzeigereihenfolge (nur gelesen, wenn noetig; Sample-Cursor liest nur die Tabelle)
    let zeitpunkte: [CMTime]

    init(_ a: Aufruf) async {
        asset = AVURLAsset(url: URL(fileURLWithPath: a.ein))
        // Fehler beim Oeffnen als saubere Meldung statt Swift-Abbruch mit Absturzbericht (gesehen 07.12. bei fehlender Datei)
        let gefunden: AVAssetTrack?
        do { gefunden = try await asset.loadTracks(withMediaType: .video).first }
        catch { fail("Quelle nicht lesbar (\(a.ein)): \(error.localizedDescription)") }
        guard let s = gefunden else { fail("keine Videospur in \(a.ein)") }
        spurID = s.trackID
        do { let f = Double(try await s.load(.nominalFrameRate)); fps = a.fps ?? f } catch { fail("Bildrate nicht lesbar: \(error.localizedDescription)") }
        dv5 = a.dv5.map { DV5Datei($0) }
        leseFormat = dv5 == nil ? fmt : kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        zuschnitt = a.zuschnitt

        let erstes: (w: Int, h: Int, pts: CMTime)
        do {
            let luecke = try await s.load(.segments).first.flatMap { $0.isEmpty ? $0.timeMapping.target.end : nil }
            anfang = luecke ?? .negativeInfinity   // ohne Luecke faellt nichts weg
            erstes = try await Self.erstesBild(asset, s, leseFormat, ab: anfang)
        } catch { fail("Reader: \(error.localizedDescription)") }
        quellW = erstes.w; quellH = erstes.h
        w = quellW - zuschnitt.l - zuschnitt.r; h = quellH - zuschnitt.t - zuschnitt.b
        if zuschnitt.noetig && (w < 160 || h < 64) { fail("Zuschnitt laesst kein Bild uebrig") }

        let tabelle = a.segmente > 1 || a.fortschritt || a.bereich != nil || dv5 != nil
        let zeigerGeht = (try? await s.load(.canProvideSampleCursors)) ?? false
        zeitpunkte = tabelle && zeigerGeht ? Self.zeitpunkte(s, erstes.pts) : []
        if let d = dv5, d.bilder != zeitpunkte.count { fail("--dv5: Kurven fuer \(d.bilder) Bilder, der Film hat \(zeitpunkte.count)") }
    }

    typealias Bilder = AVAssetReaderOutput.Provider<Paket>

    /// Leser fuer die Bilder der Quelle, noch nicht gestartet
    func bildLeser(_ r: AVAssetReader) async throws -> Bilder {
        guard let s = try await asset.loadTrack(withTrackID: spurID) else { fail("Videospur verschwunden") }
        return Self.bildLeser(r, s, leseFormat)
    }
    private static func bildLeser(_ r: AVAssetReader, _ spur: AVAssetTrack, _ format: OSType) -> Bilder {
        var form: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        if format != fmt { form[kCVPixelBufferMetalCompatibilityKey as String] = true }   // --dv5: die Grafikeinheit liest mit
        return r.outputProvider(for: AVAssetReaderTrackOutput(track: spur, outputSettings: form))
    }

    /// echte Bildgroesse und Zeitstempel aus dem ersten dekodierten Bild
    private static func erstesBild(_ asset: AVURLAsset, _ spur: AVAssetTrack, _ format: OSType, ab anfang: CMTime) async throws -> (w: Int, h: Int, pts: CMTime) {
        let r = try AVAssetReader(asset: asset)
        let bilder = bildLeser(r, spur, format)
        try r.start()
        defer { r.cancelReading() }
        while let sb = try await bilder.next() {
            guard let ib = sb.bildpuffer, CMTimeCompare(sb.presentationTimeStamp, anfang) >= 0 else { continue }
            if CVPixelBufferGetPixelFormatType(ib) != format { fail("Dekoder liefert nicht das verlangte Bildformat") }
            return (CVPixelBufferGetWidth(ib), CVPixelBufferGetHeight(ib), sb.presentationTimeStamp)
        }
        fail("kein Bild dekodierbar")
    }

    private static func zeitpunkte(_ spur: AVAssetTrack, _ erstesBild: CMTime) -> [CMTime] {
        guard let c = spur.makeSampleCursor(presentationTimeStamp: .zero) else { return [] }
        var liste = [c.presentationTimeStamp]
        while c.stepInPresentationOrder(byCount: 1) == 1 { liste.append(c.presentationTimeStamp) }
        for k in 1..<liste.count where CMTimeCompare(liste[k], liste[k - 1]) <= 0 { fail("Zeitstempel nicht streng steigend bei Bild \(k)") }
        // Die Bildtabelle zaehlt in Medienzeit, der Leser liefert Anzeigezeit (Schnittliste/B-Bild-Versatz, z. B. 2 Bilder
        // = 0,083 s, gemessen 2026-12-07) -> auf das erste dekodierte Bild ausrichten.
        guard erstesBild.isValid else { return liste }
        let delta = CMTimeSubtract(liste[0], erstesBild)
        return delta.value == 0 ? liste : liste.map { CMTimeSubtract($0, delta) }
    }

    /// Nummer des Bilds (Anzeigereihenfolge) zu einem Zeitpunkt; hoechstens ein Viertel Bild daneben, sonst Abbruch statt falscher Kurve
    func bildNummer(_ pts: CMTime) -> Int {
        var a = 0, b = zeitpunkte.count
        while a < b { let m = (a + b) / 2; if CMTimeCompare(zeitpunkte[m], pts) < 0 { a = m + 1 } else { b = m } }
        func abstand(_ i: Int) -> Double { abs(zeitpunkte[i].seconds - pts.seconds) }
        guard let n = [a - 1, a].filter({ zeitpunkte.indices.contains($0) }).min(by: { abstand($0) < abstand($1) }), abstand(n) < 0.25 / fps
        else { fail("--dv5: kein Bild zum Zeitpunkt \(pts.seconds)") }
        return n
    }
}

/// Ein Teil des Films, der fuer sich gelesen, gefiltert und kodiert wird
struct Teil: Sendable {
    let index: Int
    /// filtere ab hier (Anlauf: der Filter baut ein Gedaechtnis ueber mehrere Bilder auf; ohne Anlauf war das erste Bild eines Abschnitts
    /// sichtbar weniger entrauscht, 07.12.)
    var anlauf: CMTime?
    /// kodiere Bilder mit start <= PTS < ende (nil = ab Anfang bzw. bis Schluss)
    var start: CMTime?, ende: CMTime?
    /// Leserbereich samt Referenzbildern (nil = alles)
    var lesen: CMTimeRange?
    /// Soll-Bildzahl (nur bei Abschnitten)
    var soll: Int?
    /// Bildnummer (Anzeigereihenfolge, ab 0) des ersten kodierten Bilds
    var erstes = 0
    let datei: String
    let messdatei: String?

    func kodiert(_ pts: CMTime) -> Bool {
        if let s = start, CMTimeCompare(pts, s) < 0 { return false }
        if let e = ende, CMTimeCompare(pts, e) >= 0 { return false }
        return true
    }
}

struct Aufteilung: Sendable {
    let teile: [Teil]
    /// Bilder, die kodiert werden; 0 = unbekannt (Bildtabelle nicht gelesen)
    let bilder: Int
    /// Bilder werden am Ende nachgezaehlt (mehrere Abschnitte oder --bereich)
    let zaehlen: Bool

    init(_ a: Aufruf, _ q: Quelle) {
        let z = q.zeitpunkte
        var n = a.segmente
        if n > 1 && z.count < n * 50 {
            log("Hinweis: Abschnitte nicht moeglich (\(z.count) Bilder ermittelt) - laufe in einem Stueck")
            n = 1
        }
        var von = 0, bis = z.count
        if let b = a.bereich {
            von = z.firstIndex { $0.seconds >= b.start } ?? z.count
            bis = z.firstIndex { $0.seconds >= b.start + b.dauer } ?? z.count
            if bis - von < n * 50 { fail("--bereich: zu wenige Bilder (\(bis - von)) fuer \(n) Abschnitt(e)") }
        }
        bilder = bis - von
        zaehlen = n > 1 || a.bereich != nil
        func messdatei(_ k: Int) -> String? { a.messen.map { "\($0).teil\(k + 1)" } }
        guard zaehlen else { teile = [Teil(index: 0, datei: a.aus, messdatei: messdatei(0))]; return }
        let stamm = a.aus.hasSuffix(".mov") ? String(a.aus.dropLast(4)) : a.aus
        let davor = 2, danach = 3   // Filter braucht 1 vorheriges + 2 folgende Bilder; je eins Reserve
        let warm = 8                // Anlaufbilder je Abschnitt (gefiltert, nicht kodiert)
        teile = (0..<n).map { k in
            let i = von + (bis - von) * k / n, j = von + (bis - von) * (k + 1) / n   // Bilder [i, j)
            let anlauf = max(0, i - warm)
            let l0 = max(0, anlauf - davor), l1 = min(z.count - 1, j - 1 + danach)
            let ende = l1 + 1 < z.count ? z[l1 + 1] : CMTimeAdd(z[l1], CMTime(seconds: 1.0, preferredTimescale: 600))
            return Teil(index: k, anlauf: anlauf < i ? z[anlauf] : nil, start: i > 0 ? z[i] : nil, ende: j < z.count ? z[j] : nil,
                        lesen: CMTimeRange(start: z[l0], end: ende), soll: j - i, erstes: i, datei: "\(stamm).teil\(k + 1).mov", messdatei: messdatei(k))
        }
    }
}
