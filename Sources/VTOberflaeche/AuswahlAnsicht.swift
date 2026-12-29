// Auswahl nach der Analyse: Vorschau und Angaben links, Einstellungen rechts.
import SwiftUI
import AppKit
import VTCore

// --- Auswahl nach der Analyse ----------------------------------------------------------------------------------

struct VorschauBild: View {
    let bild: NSImage?
    let info: FilmInfo
    let balkenWeg: Bool
    var body: some View {
        GeometryReader { g in
            let W = g.size.width, H = g.size.height
            let sx = W / CGFloat(info.quellW), sy = H / CGFloat(info.quellH)
            let (ob, un, li, re) = (info.balken.oben, info.balken.unten, info.balken.links, info.balken.rechts)
            let rahmen = CGRect(x: CGFloat(li) * sx, y: CGFloat(ob) * sy, width: CGFloat(info.quellW - li - re) * sx,
                                height: CGFloat(info.quellH - ob - un) * sy)
            ZStack(alignment: .topLeading) {
                Color.black
                if let b = bild {
                    Image(nsImage: b).resizable().allowedDynamicRange(.high).frame(width: W, height: H)
                } else {
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary).frame(width: W, height: H)
                }
                if info.hatBalken {
                    Rectangle().strokeBorder(balkenWeg ? Color.red : Color.gray, style: StrokeStyle(lineWidth: 2.5, dash: [10, 6]))
                        .frame(width: rahmen.width, height: rahmen.height).offset(x: rahmen.minX, y: rahmen.minY)
                    ForEach(beschriftungen(rahmen, W, H), id: \.0) { t in
                        Text(t.1).font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill((balkenWeg ? Color.red : Color.gray).opacity(0.85)))
                            .position(t.2)
                    }
                }
            }
        }
        .aspectRatio(info.seiten, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .environment(\.layoutDirection, .leftToRight)   // Filmbild nie spiegeln (Arabisch/Hebraeisch): links bleibt links
    }
    func beschriftungen(_ r: CGRect, _ W: CGFloat, _ H: CGFloat) -> [(Int, String, CGPoint)] {
        let (ob, un, li, re) = (info.balken.oben, info.balken.unten, info.balken.links, info.balken.rechts)
        var e: [(Int, String, CGPoint)] = []
        if ob > 0 { e.append((0, String(localized: "\(ob) px"), CGPoint(x: W / 2, y: max(r.minY / 2, 10)))) }
        if un > 0 { e.append((1, String(localized: "\(un) px"), CGPoint(x: W / 2, y: min((r.maxY + H) / 2, H - 10)))) }
        if li > 0 { e.append((2, String(localized: "\(li) px"), CGPoint(x: max(r.minX / 2, 24), y: H / 2))) }
        if re > 0 { e.append((3, String(localized: "\(re) px"), CGPoint(x: min((r.maxX + W) / 2, W - 24), y: H / 2))) }
        return e
    }
}

struct AuswahlAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                if let e = m.gewaehlt, e.stand.istProblem {
                    platzhalter(e)   // Problem: Meldung mit Knoepfen, auch wenn der Film schon analysiert war
                } else if let e = m.gewaehlt, e.stand == .fertig {
                    // bis 1.5.0 stand hier nach einem Neustart der Einlese-Balken mit "wartet auf die Analyse"
                    FertigKarte(e: e, m: m).frame(width: 560, alignment: .topLeading)
                } else if let e = m.gewaehlt, let info = e.info {
                    // feste Hoehe aus dem Seitenverhaeltnis: sonst behaelt das Fenster seine Groesse und das Bild schrumpft
                    // (gemessen 08.12.: Fenster blieb 980x552, nachdem die Vorschau erschien)
                    VorschauBild(bild: e.vorschau, info: info, balkenWeg: m.einstellung(Aufloesung(info.quellW, info.quellH)).balkenWeg)
                        .frame(width: 560, height: (560 / info.seiten).rounded())
                    Fluss(abstand: 6) {   // Info-Kaesten brechen bei Platzmangel in die naechste Zeile um
                        Chip(text: info.aufloesung, hdr: false)
                        ForEach(info.formate.indices, id: \.self) { i in Chip(text: info.formate[i].0, hdr: info.formate[i].1) }
                        Chip(text: info.dauer, hdr: false)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        GridRow {
                            Text("Datei").foregroundStyle(.secondary)
                            HStack(spacing: 6) {
                                Text(info.dateiName).lineLimit(1).truncationMode(.middle)
                                // auch ein einzelner Film laesst sich wieder entfernen (vorher nur ersetzen)
                                if !m.istListe {
                                    Button { m.entfernenMitFrage(e) } label: { Image(systemName: "xmark.circle.fill") }
                                        .buttonStyle(.plain).foregroundStyle(.secondary).help("aus der Liste nehmen")
                                        .accessibilityLabel(Text("Aus der Liste nehmen"))
                                }
                            }
                        }
                        GridRow { Text("Ton").foregroundStyle(.secondary); Text(info.tonText).lineLimit(3).help(info.tonText) }
                        GridRow { Text("Untertitel").foregroundStyle(.secondary); Text(info.untertitelText).lineLimit(3).help(info.untertitelText) }
                    }
                } else if let e = m.gewaehlt {
                    platzhalter(e)
                }
                if m.istListe { ListenAnsicht(m: m, modus: .auswahl) }
            }
            .frame(width: 560)
            EinstellungsKasten(m: m)
        }
        .padding(20)
    }

    /// gewaehlter Eintrag noch in der Analyse oder mit Problem
    @ViewBuilder func platzhalter(_ e: Eintrag) -> some View {
        if let p = e.stand.problem {
            VStack(alignment: .leading, spacing: 14) {
                ProblemInhalt(e: e, p: p)
                ProblemKnoepfe(e: e, m: m, standardTaste: false)
            }
            .padding(20)
            .frame(width: 560, alignment: .topLeading)
            .frame(minHeight: 315, alignment: .top)
            .grauerKasten()
        } else {
            VStack(spacing: 10) {
                ProgressView(value: e.analyseAnteil).frame(width: 360)
                Text(e.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(e.analyseText).foregroundStyle(.secondary).monospacedDigit()
                Button("Aus der Liste nehmen") { m.entfernenMitFrage(e) }
            }
            .padding(20)
            .frame(width: 560, height: 315)
            .grauerKasten()
        }
    }
}
