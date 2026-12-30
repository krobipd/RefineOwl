// vtenc: ein Abschnitt des Films - lesen, zuschneiden, entrauschen, messen, kodieren, schreiben. Mehrere laufen gleichzeitig.
import Foundation
import AVFoundation
import VideoToolbox
import CoreVideo
import CoreMedia
import Synchronization

/// fertige Bilder aller Abschnitte
final class Fortschritt: Sendable {
    private struct Stand { var fertig = 0; var a: Date?, b: Date? }
    private let stand = Mutex(Stand())
    /// --bereich (Tempo-Messung der App): Zeitpunkte bei 20 % und 80 % der Bilder -> fps_mitte ohne Anlauf und Auslauf,
    /// sonst benachteiligen die Anlaufkosten je Abschnitt in kurzen Stuecken die hoeheren Abschnittszahlen
    private let marken: (Int, Int)
    init(mitteVon bilder: Int?) { marken = bilder.map { ($0 / 5, $0 * 4 / 5) } ?? (-1, -1) }
    var fertig: Int { stand.withLock { $0.fertig } }
    func eins() {
        stand.withLock {
            $0.fertig += 1
            if $0.fertig == marken.0 { $0.a = Date() } else if $0.fertig == marken.1 { $0.b = Date() }
        }
    }
    var tempoMitte: Double? {
        stand.withLock { s in
            guard let a = s.a, let b = s.b, b > a else { return nil }
            return Double(marken.1 - marken.0) / b.timeIntervalSince(a)
        }
    }
}

/// Bilder zwischen Encoder und Datei zaehlen: kommt das Laufwerk nicht nach, wartet das Kodieren, statt den Speicher zu fuellen
final class Stau: Sendable {
    private let unterwegs = Mutex(0)
    private var zuViele: Bool { unterwegs.withLock { $0 >= 240 } }   // mehr als der Encoder selbst zurueckhaelt
    func dazu() async {
        while zuViele { try? await Task.sleep(for: .milliseconds(1)) }
        unterwegs.withLock { $0 += 1 }
    }
    func weg() { unterwegs.withLock { $0 -= 1 } }
}

actor Abschnitt {
    private let a: Aufruf, q: Quelle, teil: Teil, fortschritt: Fortschritt
    private var messer: Messer?
    private var eingereicht = 0
    private var nummer: Int { teil.index + 1 }
    private var firstPTS = CMTime.invalid, lastPTS = CMTime.invalid
    private var zeiten: [Double] = []    // Zeitpunkt jedes kodierten Bilds (s, Anzeigereihenfolge)
    // Filter werden nacheinander eingerichtet (vorbereiten): gleichzeitiges Einrichten liess Apples
    // Konfiguration falsche Hoechstmasse melden ("frameWidth is greater than maximumDimensions", 2026-12-07)
    private let proc = VTFrameProcessor()
    private var prevN = 1, nextN = 2
    private var dstPool: CVPixelBufferPool?
    private var cropPool: CVPixelBufferPool?
    private var transfer: VTPixelTransferSession?
    private var umrechner: DV5Umrechner?
    // Lesefenster: die Bilder rund um das gerade bearbeitete (der Filter sieht Vorgaenger und Nachfolger)
    private var fenster: [Int: (bild: VTFrameProcessorFrame, dauer: CMTime)] = [:]
    private var gelesen = 0, amEnde = false
    private var gelesenPTS = CMTime.invalid

    init(_ a: Aufruf, _ q: Quelle, _ teil: Teil, _ fortschritt: Fortschritt) { self.a = a; self.q = q; self.teil = teil; self.fortschritt = fortschritt }

    func vorbereiten() {
        if a.messen != nil { messer = Messer(q.w, q.h) }
        if let d = q.dv5 { umrechner = DV5Umrechner(d, a, q) } else if q.zuschnitt.noetig {   // --dv5 schneidet selbst zu
            var t: VTPixelTransferSession?
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &t) == noErr, let ts = t else {
                fail("Pixel-Umrechner nicht verfuegbar")
            }
            VTSessionSetProperty(ts, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_CropSourceToCleanAperture)
            transfer = ts
            let form: [String: Any] = [kCVPixelBufferWidthKey as String: q.w, kCVPixelBufferHeightKey as String: q.h,
                                    kCVPixelBufferPixelFormatTypeKey as String: fmt,
                                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
            guard CVPixelBufferPoolCreate(nil, nil, form as CFDictionary, &cropPool) == kCVReturnSuccess else { fail("Zuschnitt-Pool") }
        }
        guard a.filtern else { return }
        guard let cfg = VTTemporalNoiseFilterConfiguration(frameWidth: q.w, frameHeight: q.h, sourcePixelFormat: fmt) else {
            fail("Filter lehnt \(q.w)x\(q.h) &xv0 ab")
        }
        prevN = max(1, Int(cfg.previousFrameCount ?? 1)); nextN = max(1, Int(cfg.nextFrameCount ?? 2))
        var form = cfg.destinationPixelBufferAttributes
        form[kCVPixelBufferWidthKey as String] = q.w; form[kCVPixelBufferHeightKey as String] = q.h
        form[kCVPixelBufferPixelFormatTypeKey as String] = fmt
        if form[kCVPixelBufferIOSurfacePropertiesKey as String] == nil { form[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: any Sendable]() }
        guard CVPixelBufferPoolCreate(nil, nil, form as CFDictionary, &dstPool) == kCVReturnSuccess else { fail("Pixelpuffer-Pool") }
        do { try proc.startSession(configuration: cfg) } catch { fail("Filter-Start Abschnitt \(nummer): \(error)") }
    }

    /// Was ein fertiger Abschnitt zurueckgibt
    struct Ergebnis: Sendable { let bilder: Int, erstePTS, letztePTS: CMTime, zeiten: [Double] }

    func laufen() async -> Ergebnis {
        let (strom, ausgang) = Ausgang.makeStream()
        let stau = Stau(), t = teil, f = fortschritt
        // ein Schreibfehler beendet das Programm sofort (bis 1.4.2 erst am Ende des Abschnitts - nach dem ganzen Film)
        let schreiber = Task.detached { do { return try await schreiben(strom, nach: t.datei, stau, f) } catch { fail("Schreiben (Abschnitt \(t.index + 1)): \(error)") } }
        do { try await kodieren(ausgang, stau) } catch { fail("Abschnitt \(nummer): \(error)") }
        ausgang.finish()
        let kodiert = await schreiber.value
        if kodiert != eingereicht { fail("Abschnitt \(nummer): kodiert \(kodiert) von \(eingereicht)") }
        if let x = teil.soll, x != kodiert { fail("Abschnitt \(nummer): \(kodiert) statt \(x) Bilder") }
        messungSichern(kodiert)
        return Ergebnis(bilder: kodiert, erstePTS: firstPTS, letztePTS: lastPTS, zeiten: zeiten)
    }

    /// Lesen, zuschneiden bzw. umrechnen, filtern, messen, an den Encoder geben - Bild fuer Bild in Anzeigereihenfolge
    private func kodieren(_ ausgang: Ausgang.Continuation, _ stau: Stau) async throws {
        let reader = try AVAssetReader(asset: q.asset)
        if let rr = teil.lesen { reader.timeRange = rr }
        let quelle = try await q.bildLeser(reader)
        try reader.start()
        let session = makeEncoder(a, q)

        var i = 0, sprung = true   // sprung: das erste gefilterte Bild hat keine Vorgeschichte
        try await lesen(quelle, bis: nextN)
        while let (bild, dauer) = fenster[i] {
            try await lesen(quelle, bis: i + nextN)
            let pts = bild.presentationTimeStamp
            if let e = teil.ende, CMTimeCompare(pts, e) >= 0 { break }   // Rest sind nur Referenzen des Vorgaengers
            let kodiert = teil.kodiert(pts)
            let anlauf = !kodiert && a.filtern && teil.anlauf.map { CMTimeCompare(pts, $0) >= 0 } ?? false
            var fertig = bild.buffer
            if a.filtern && (kodiert || anlauf) { fertig = try await filtern(i, neu: sprung); sprung = false }
            // Messung nach dem Filter; nicht kodierte Bilder nur fuer die Szenen-Abstaende (Histogramm-Gedaechtnis)
            if kodiert || anlauf || !a.filtern { messer?.messe(fertig, index: kodiert ? teil.erstes + eingereicht : nil) }
            if kodiert {
                if !firstPTS.isValid { firstPTS = pts }
                lastPTS = pts
                zeiten.append(pts.seconds)
                await stau.dazu()
                encodeFrame(session, fertig, pts, dauer, ausgang)
                eingereicht += 1
            }
            fenster[i - prevN] = nil
            i += 1
        }
        if a.diagnose {
            log(String(format: "  Abschnitt %d: gelesen %d (letztes PTS %.4f), kodiert-Start %.4f, erstes kodiertes %.4f, letztes %.4f, eingereicht %d, Soll %d",
                       nummer, gelesen, gelesenPTS.seconds, teil.start?.seconds ?? -1, firstPTS.seconds, lastPTS.seconds, eingereicht, teil.soll ?? -1))
        }
        if let u = umrechner { log(String(format: "  Farbumrechnung Abschnitt %d: %d Bilder, %.1f ms/Bild", nummer, u.anzahl, u.sekunden / Double(max(u.anzahl, 1)) * 1000)) }
        reader.cancelReading()
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        if a.filtern { proc.endSession() }
        VTCompressionSessionInvalidate(session)
    }

    /// Lesefenster bis einschliesslich Bild `n` fuellen (oder bis zum Ende der Quelle)
    private func lesen(_ quelle: Quelle.Bilder, bis n: Int) async throws {
        while !amEnde && gelesen <= n {
            guard let sb = try await quelle.next() else { amEnde = true; return }
            guard let roh = sb.bildpuffer, CMTimeCompare(sb.presentationTimeStamp, q.anfang) >= 0 else { continue }   // Fuellbild: Quelle.anfang
            if CVPixelBufferGetPixelFormatType(roh) != q.leseFormat { fail("Dekoder liefert nicht das verlangte Bildformat") }
            if (CVPixelBufferGetWidth(roh), CVPixelBufferGetHeight(roh)) != (q.quellW, q.quellH) { fail("Bildgroesse wechselt bei Bild \(gelesen)") }
            let pts = sb.presentationTimeStamp
            if gelesenPTS.isValid && CMTimeCompare(pts, gelesenPTS) <= 0 { fail("Zeitstempel nicht streng steigend (Abschnitt \(nummer))") }
            gelesenPTS = pts
            let bild = if let u = umrechner { u.umrechnen(roh, q.bildNummer(pts)) } else if q.zuschnitt.noetig { zuschneiden(roh) } else { roh }
            var dauer = sb.duration
            if !dauer.isValid || dauer.value == 0 { dauer = CMTime(value: 1000, timescale: Int32((q.fps * 1000).rounded())) }
            guard let f = VTFrameProcessorFrame(buffer: bild, presentationTimeStamp: pts) else { fail("Bild nicht IOSurface") }
            fenster[gelesen] = (f, dauer)
            gelesen += 1
        }
    }

    private func zuschneiden(_ roh: CVPixelBuffer) -> CVPixelBuffer {
        let z = q.zuschnitt
        CVBufferSetAttachment(roh, kCVImageBufferCleanApertureKey, [
            kCVImageBufferCleanApertureWidthKey: q.w, kCVImageBufferCleanApertureHeightKey: q.h,
            kCVImageBufferCleanApertureHorizontalOffsetKey: Double(z.l - z.r) / 2.0,
            kCVImageBufferCleanApertureVerticalOffsetKey: Double(z.t - z.b) / 2.0] as CFDictionary, .shouldPropagate)
        var p: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, cropPool!, &p)
        guard let ziel = p else { fail("Zuschnitt-Puffer") }
        let r = VTPixelTransferSessionTransferImage(transfer!, from: roh, to: ziel)
        if r != noErr { fail("Zuschnitt fehlgeschlagen (\(r))") }
        CVBufferRemoveAttachment(ziel, kCVImageBufferCleanApertureKey)   // Ergebnis ist vollflaechig
        return ziel
    }

    /// Bild `i` entrauschen; `neu`: ohne Gedaechtnis beginnen
    private func filtern(_ i: Int, neu: Bool) async throws -> CVPixelBuffer {
        let bild = fenster[i]!.bild
        let davor = stride(from: prevN, through: 1, by: -1).compactMap { fenster[i - $0]?.bild }
        let danach = (1...nextN).compactMap { fenster[i + $0]?.bild }
        var p: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, dstPool!, &p)
        guard let puffer = p, let ziel = VTFrameProcessorFrame(buffer: puffer, presentationTimeStamp: bild.presentationTimeStamp),
              let angaben = VTTemporalNoiseFilterParameters(sourceFrame: bild, nextFrames: danach, previousFrames: davor, destinationFrame: ziel,
                                                            filterStrength: a.staerke, hasDiscontinuity: neu) else { fail("Filter-Parameter") }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in   // nicht die fertige async-Fassung (Aufruf.swift)
            proc.process(parameters: angaben, completionHandler: { _, e in if let e = e { c.resume(throwing: e) } else { c.resume() } })
        }
        return puffer
    }

    private func messungSichern(_ kodiert: Int) {
        guard let m = messer, let pfad = teil.messdatei else { return }
        if m.zeilen.count != kodiert { fail("Abschnitt \(nummer): \(m.zeilen.count) Messzeilen statt \(kodiert)") }
        do { try (m.zeilen.joined(separator: "\n") + "\n").write(toFile: pfad, atomically: true, encoding: .utf8) }
        catch { fail("Messdatei: \(error)") }
        log(String(format: "  Messung Abschnitt %d: %d Bilder, %.1f ms/Bild (%dx%d)", nummer, m.anzahl, m.sekunden / Double(max(m.anzahl, 1)) * 1000, m.mw, m.mh))
    }
}

/// Schreibt die kodierten Bilder in der Reihenfolge des Encoders in eine Datei; liefert ihre Anzahl
private func schreiben(_ kodiert: Ausgang, nach datei: String, _ stau: Stau, _ fortschritt: Fortschritt) async throws -> Int {
    try? FileManager.default.removeItem(atPath: datei)
    let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: datei), fileType: .mov)
    var eingang: AVAssetWriterInput.SampleBufferReceiver?
    var n = 0
    for try await sb in kodiert {
        if eingang == nil {   // das Format steht erst im ersten kodierten Bild
            eingang = writer.inputReceiver(for: AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: sb.formatDescription))
            try writer.start()
            writer.startSession(atSourceTime: sb.presentationTimeStamp)
        }
        try await eingang!.append(sb)
        n += 1
        stau.weg(); fortschritt.eins()
    }
    guard let e = eingang else { throw Abschnittsfehler(text: "nichts kodiert") }
    e.finish()
    await writer.finishWriting()
    if writer.status != .completed { throw writer.error ?? Abschnittsfehler(text: "Datei nicht abgeschlossen") }
    return n
}
