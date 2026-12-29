// Fertig, Fehler und die Frage bei vorhandener Zieldatei.
import SwiftUI
import AppKit
import VTCore

// --- Fertig / Fehler -------------------------------------------------------------------------------------------------

/// Ergebnis eines fertigen Films: Name, Dauer, Groesse, Pruefungen, Ort
struct FertigWerte: View {
    let e: Eintrag
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Fertig", systemImage: "checkmark.circle.fill").font(.title2.bold()).foregroundStyle(.green)
            Text("\(e.ergebnisZiel?.lastPathComponent ?? "") ist fertig").font(.headline).lineLimit(2).truncationMode(.middle)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow { Text("Dauer").foregroundStyle(.secondary); Text(dauerText(e.ergebnisSekunden)) }
                GridRow { Text("Größe").foregroundStyle(.secondary); Text(ByteCountFormatter.string(fromByteCount: e.ergebnisBytes, countStyle: .decimal)) }
                GridRow { Text("Prüfungen").foregroundStyle(.secondary); Text("alle bestanden").foregroundStyle(.green).fontWeight(.semibold) }
                GridRow { Text("Ort").foregroundStyle(.secondary); Text(e.ergebnisZiel?.deletingLastPathComponent().path ?? "").lineLimit(1).truncationMode(.head) }
            }
            if e.quelleBlieb { Text(quelleBliebText).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// Angeklickter fertiger Film in der Liste
struct FertigKarte: View {
    let e: Eintrag
    let m: AppModell
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FertigWerte(e: e)
            HStack {
                if let z = e.ergebnisZiel { Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([z]) } }
                if e.protokollPfad != nil { Button("Protokoll im Finder zeigen") { m.protokollZeigen(e) } }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .grauerKasten()
    }
}

struct FertigAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        if m.istListe { listeFertig } else { einzeln }
    }

    var einzeln: some View {
        let e = m.liste.first
        return VStack(alignment: .leading, spacing: 12) {
            if let e = e { FertigWerte(e: e) }
            HStack {
                Spacer()
                Button("Schließen") { m.schliessen() }.controlSize(.large)
                Button("Ordner öffnen") { m.ordnerOeffnen() }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(24).frame(width: 520)
    }

    var listeFertig: some View {
        let fertig = m.liste.filter { $0.stand == .fertig }
        let probleme = m.anzahl(.probleme)
        let bytes = fertig.reduce(Int64(0)) { $0 + $1.ergebnisBytes }
        return VStack(alignment: .leading, spacing: 12) {
            Label(probleme == 0 ? String(localized: "Liste fertig") : String(localized: "Liste fertig – \(probleme) Filme mit Problem"),
                  systemImage: probleme == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title2.bold()).foregroundStyle(probleme == 0 ? Color.green : Color.orange)
            Text(punktZeile([String(localized: "\(fertig.count) fertig")] + (probleme > 0 ? [String(localized: "\(probleme) übersprungen")] : [])
                            + [ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal), dauerText(m.listeDauer)]))
                .foregroundStyle(.secondary)
            ListenAnsicht(m: m, modus: .fertig)
            SpeicherHinweis(m: m)
            Text(probleme > 0 ? "Klick auf einen Film: bei einem Problem die Meldung, sonst sein Protokoll im Finder"
                 : "Klick auf einen Film zeigt sein Protokoll im Finder").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Schließen") { m.schliessen() }.controlSize(.large)
                Button("Ordner öffnen") { m.ordnerOeffnen() }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                    .disabled(fertig.isEmpty)
            }
            .padding(.top, 6)
        }
        .padding(24).frame(width: 640)
    }
}

struct FehlerAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        if let e = m.liste.first, m.liste.count == 1, let p = e.stand.problem {
            VStack(alignment: .leading, spacing: 16) {
                ProblemInhalt(e: e, p: p)
                ProblemKnoepfe(e: e, m: m)
            }
            .padding(24).frame(width: 580)
        } else {
            einfach
        }
    }
    var einfach: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Das hat nicht geklappt", systemImage: "xmark.octagon.fill").font(.title2.bold()).foregroundStyle(.red)
            ScrollView { Text(m.fehlerText).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 160)
            HStack {
                if m.protokollPfad != nil { Button("Protokoll im Finder zeigen") { m.protokollZeigen() } }
                Spacer()
                Button("Zurück") { m.zurueck() }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(24).frame(width: 560)
    }
}


/// Frage bei vorhandener Zieldatei vor dem Start: Ersetzen / Beide behalten / Abbrechen, Woerter wie im Finder.
/// Ohne Antwort wird der Film beim Start uebersprungen und fragt dann in seiner Meldung.
public struct ZielFrage: View {
    let e: Eintrag
    @Bindable var m: AppModell
    let name: String
    public init(e: Eintrag, m: AppModell, name: String) { self.e = e; self.m = m; self.name = name }
    @ViewBuilder var neben: some View {
        Button(abbrechenKnopf) { m.ausfuehren(.zielAbbrechen, e) }.fixedSize()
        Button("Aus der Liste nehmen") { m.ausfuehren(.ausListe, e) }.fixedSize()
    }
    @ViewBuilder var antworten: some View {
        Button("Ersetzen") { m.ausfuehren(.ersetzen, e) }.fixedSize()
        Button("Beide behalten") { m.ausfuehren(.beideBehalten, e) }.buttonStyle(.borderedProminent).fixedSize()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(zielFrage(name), systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            // passt alles in eine Zeile, eine Zeile; sonst Nebenknoepfe oben (umbrechend), Antworten darunter - nie abgeschnitten
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { neben; Spacer(minLength: 8); antworten }
                VStack(alignment: .trailing, spacing: 8) {
                    Fluss(abstand: 8) { neben }.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) { Spacer(minLength: 0); antworten }
                }
            }
        }
    }
}
