// Status waehrend des Kodierens.
import SwiftUI
import AppKit
import VTCore

// --- Status waehrend des Kodierens -------------------------------------------------------------------------------

struct StatusAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        // angehalten und nur noch ein Film uebrig: Fortsetzen gibt es nur in der Listenansicht
        if m.istListe || ![.laeuft, .ruht].contains(m.stapel) { ListenStatus(m: m) } else { EinzelStatus(m: m) }
    }
}

/// Ein Film: Ansicht wie in 1.0
struct EinzelStatus: View {
    @Bindable var m: AppModell
    @AppStorage("detailsOffen") var detailsOffen = true
    var body: some View {
        let l = m.lauf
        VStack(alignment: .leading, spacing: 12) {
            Text(m.quelle?.lastPathComponent ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(prozent(l.gesamtAnteil)).font(.system(size: 48, weight: .bold)).monospacedDigit()
                Text("gesamt · fertig gegen \(Text(l.fertigUm, format: .dateTime.hour().minute()).bold().foregroundStyle(.primary)) Uhr").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProgressView(value: l.gesamtAnteil).controlSize(.large)
            Schrittliste(l: l)
            Klappbereich(titel: Text("Details"), offen: $detailsOffen) { Kacheln(l: l).padding(.top, 8) }
            HStack(alignment: .center, spacing: 12) {
                // einfacher Text, darf umbrechen statt abgeschnitten zu werden
                Text(AppModell.wachText).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Abbrechen") { m.abbrechenFrage = true }.fixedSize()
            }
        }
        .padding(20).frame(width: 660)
        .confirmationDialog("Kodieren abbrechen?", isPresented: $m.abbrechenFrage) {
            Button("Kodieren abbrechen", role: .destructive) { m.abbrechen() }
            Button(abbrechenKnopf, role: .cancel) {}
        } message: { Text("Die Zwischendateien werden gelöscht, du kommst zurück zur Auswahl.") }
    }
}

/// Schritte eines Films (nur was bei ihm wirklich passiert)
public struct Schrittliste: View {
    let l: Laufstatus
    public init(l: Laufstatus) { self.l = l }
    public var body: some View {
        VStack(spacing: 0) {
            ForEach(l.schritte.indices, id: \.self) { i in
                zeile(l.schritte[i].0, l.schritte[i].1)
                if i < l.schritte.count - 1 { Divider() }
            }
        }
    }
    /// Schritt, der gerade dran ist. Zwischen zwei Teilen (vorbereitet/kodiert) ist der letzte Schritt fertig und der naechste
    /// "wartet" (bis 1.4.0 stand hier minutenlang 100 %: der Film wartete, bis der naechste
    /// eingelesen war, die Liste zeigte weiter "Kodieren 100 %")
    var dran: Schritt? {
        guard l.wartetAufTeil, let s = l.schritt else { return l.schritt }
        return l.schritte.first { $0.0 > s }?.0 ?? s
    }
    func zeile(_ n: Schritt, _ text: String) -> some View {
        // fertiger Film: alle Schritte abgehakt, auch der letzte (bis 1.2.1 fehlte der Haken beim Kopieren)
        let d = dran, wartet = l.wartetAufTeil && d != l.schritt
        let fertig = l.fertig || (d.map { n < $0 } ?? false), jetzt = !l.fertig && n == d
        return HStack(spacing: 10) {
            Image(systemName: fertig ? "checkmark.circle.fill" : jetzt ? "circle.inset.filled" : "circle")
                .foregroundStyle(fertig ? .green : jetzt ? Color.accentColor : .secondary)
            Text(text).fontWeight(jetzt ? .semibold : .regular).foregroundStyle(fertig || jetzt ? .primary : .secondary)
            Spacer()
            if fertig, let d = l.schrittDauer[n] { Text(dauerText(max(1, d))).foregroundStyle(.secondary).monospacedDigit() }
            if jetzt && wartet { Text("wartet").foregroundStyle(.secondary) }
            else if jetzt && [.einlesen, .tempo, .kodieren, .verschieben].contains(n) { Text(prozent(l.schrittAnteil)).fontWeight(.semibold).monospacedDigit() }
        }
        .padding(.vertical, 6)
    }
}

/// Kacheln mit Bild, Tempo, Zeiten, Einstellungen eines Films
struct Kacheln: View {
    let l: Laufstatus
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            kachel("Bild", l.gesamt > 0 ? "\(l.bilder.formatted()) / \(l.gesamt.formatted())" : "–")
            kachel("Tempo", tempoText)
            kachel("vergangen", dauerText(l.vergangen))
            kachel("verbleibend", String(localized: "ca. \(dauerText(l.verbleibend))"))
            kachel("Entrauschen", l.staerkeText)
            kachel("Bild nach Zuschnitt", l.bildText)
            kachel("Dolby Vision", l.dvText)
            kachel("Ziel", l.zielText)
        }
    }
    /// Bilder/s und Abschnittszahl als zwei feste Zeilen (eine Zeile brach zwischen Zahl und "Abschnitte" um)
    var tempoText: String {
        let t = [l.fps > 0 ? String(localized: "\(Int(l.fps.rounded())) Bilder/s") : nil,
                 l.abschnitte > 0 ? String(localized: "\(l.abschnitte) Abschnitte") : nil].compactMap { $0 }
        return t.isEmpty ? "–" : t.joined(separator: "\n")
    }
    func kachel(_ titel: LocalizedStringKey, _ wert: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titel).font(.callout).foregroundStyle(.secondary).fontWeight(.regular)
            Text(wert).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .umrandeterKasten()
    }
}

/// Dateiname + Schritt in einer Zeile: der Schritt bleibt ganz, der Name wird in der Mitte gekuerzt (Ende "…E13.mkv"
/// bleibt sichtbar - vorher kuerzte die Mitte der ganzen Zeile, bei langen Schritt-Texten fiel das Namensende weg)
@MainActor func nameUndSchritt(_ e: Eintrag, fett: Bool) -> some View {
    HStack(spacing: 0) {
        Text(e.name).fontWeight(fett ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
        Text(" · " + schrittText(e)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
    }
}

@MainActor func schrittText(_ e: Eintrag) -> String {
    let l = e.lauf
    guard let s = l.schritt, let t = l.schritte.first(where: { $0.0 == s })?.1 else { return e.stand == .einlesen ? String(localized: "wird eingelesen") : "–" }
    return [.einlesen, .tempo, .kodieren, .verschieben].contains(s) ? punktZeile([t, prozent(l.schrittAnteil)]) : t
}

/// Liste (auch 30 Eintraege: wie viel ist gemacht, wie viel kommt noch)
public struct ListenStatus: View {
    @Bindable var m: AppModell
    @AppStorage("detailsOffenListe") var detailsOffen = false
    @State var gewaehltID: UUID?
    public init(m: AppModell, gewaehltID: UUID? = nil) { self.m = m; _gewaehltID = State(initialValue: gewaehltID) }
    public var body: some View {
        let fertig = m.anzahl(.fertig)
        let gewaehlt = m.liste.first { $0.id == gewaehltID }
        let det = gewaehlt.flatMap { $0.lauf.schritt != nil ? $0 : nil } ?? m.aktuell
        // vor dem letzten Neustart fertig geworden: keine Schritte mehr bekannt, nur das Ergebnis
        let fertigOhneSchritte = gewaehlt.flatMap { $0.stand == .fertig && $0.lauf.schritt == nil ? $0 : nil }
        VStack(alignment: .leading, spacing: 12) {
            Text("Liste · \(fertig) von \(m.liste.count) fertig").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(prozent(m.listeAnteil)).font(.system(size: 48, weight: .bold)).monospacedDigit()
                if !m.ruhtAngehalten {   // angehalten: keine Uhrzeit, sie wuerde mit jeder Minute falsch
                    Text("fertig gegen \(Text(m.listeFertigUm, format: .dateTime.hour().minute()).bold().foregroundStyle(.primary)) Uhr · noch ca. \(dauerText(m.listeRest))")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ProgressView(value: m.listeAnteil).controlSize(.large)
            Fluss(abstand: 6) {
                let n = { (f: ListenFilter) in m.anzahl(f) }
                zaehler(.fertig, "checkmark.circle.fill", String(localized: "\(n(.fertig)) fertig"), String(localized: "nur fertige zeigen"), .green)
                zaehler(.laeuft, "circle.inset.filled", String(localized: "\(n(.laeuft)) läuft"), String(localized: "nur laufende zeigen"), .accentColor)
                zaehler(.vorbereitet, "arrow.down.circle.fill", String(localized: "\(n(.vorbereitet)) vorbereitet"), String(localized: "nur vorbereitete zeigen"), .teal)
                zaehler(.wartet, "circle", String(localized: "\(n(.wartet)) wartet"), String(localized: "nur wartende zeigen"), .secondary)
                zaehler(.probleme, "exclamationmark.triangle.fill", String(localized: "\(n(.probleme)) Probleme"), String(localized: "nur Probleme zeigen"), .orange)
            }
            switch m.stapel {
            case .angehalten(let g): Label(g, systemImage: "pause.circle.fill").foregroundStyle(.orange).fontWeight(.semibold)
            case .haeltAn: Label("Hält nach dem laufenden Film an", systemImage: "pause.circle").foregroundStyle(.secondary)
            default: EmptyView()
            }
            SpeicherHinweis(m: m)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("Jetzt").foregroundStyle(.secondary)
                    if let h = m.liste.first(where: { $0.stand == .kodieren }) ?? m.liste.first(where: { $0.stand.laeuft }) {
                        nameUndSchritt(h, fett: true)
                    } else {
                        Text("–").foregroundStyle(.secondary)
                    }
                }
                if let n = m.nebenher {
                    GridRow {
                        Text("Nebenher").foregroundStyle(.secondary)
                        nameUndSchritt(n, fett: false)
                    }
                }
            }
            if let f = fertigOhneSchritte {
                FertigKarte(e: f, m: m)
            } else if let d = det {
                Klappbereich(titel: Text("Details · \(d.name)"), offen: $detailsOffen) {
                    VStack(alignment: .leading, spacing: 10) {
                        Schrittliste(l: d.lauf)
                        Kacheln(l: d.lauf)
                    }
                    .padding(.top, 6)
                }
            }
            ListenAnsicht(m: m, modus: .status, gewaehlt: $gewaehltID, knapp: detailsOffen)
            HStack(alignment: .center, spacing: 12) {
                Text(m.ruhtAngehalten ? "" : AppModell.wachTextListe).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                switch m.stapel {
                case .laeuft: Button("Nach diesem Film anhalten") { m.anhalten() }.fixedSize()
                case .haeltAn: Button("Doch weitermachen") { m.weiter() }.fixedSize()
                case .angehalten: Button("Fortsetzen") { m.weiter() }.buttonStyle(.borderedProminent).fixedSize()
                case .ruht: EmptyView()
                }
                Button("Abbrechen") { m.abbrechenFrage = true }.fixedSize()
            }
        }
        .padding(20).frame(width: 660)
        .confirmationDialog("Liste abbrechen?", isPresented: $m.abbrechenFrage) {
            Button("Liste abbrechen", role: .destructive) { m.abbrechen() }
            Button(abbrechenKnopf, role: .cancel) {}
        } message: { Text("Laufende Filme werden abgebrochen und ihre Zwischendateien gelöscht. Fertige bleiben fertig, der Rest wartet in der Liste.") }
    }

    func zaehler(_ f: ListenFilter, _ symbol: String, _ text: String, _ hilfe: String, _ farbe: Color) -> some View {
        let n = m.anzahl(f), an = m.filter == f
        return Button { m.filter = an ? nil : f } label: {
            Label(text, systemImage: symbol)
                .labelStyle(.titleAndIcon).font(.callout.weight(.semibold)).monospacedDigit()
                .foregroundStyle(n == 0 && !an ? Color.secondary : farbe == .secondary ? Color.primary : farbe)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(an ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
                .overlay(Capsule().strokeBorder(an ? Color.accentColor.opacity(0.6) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(an ? String(localized: "alle zeigen") : hilfe)
    }
}
