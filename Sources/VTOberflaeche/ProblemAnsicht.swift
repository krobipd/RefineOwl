// Ansichten fuer Probleme: jede Meldung gleich aufgebaut - Titel, Warum, Erhalten, Was tun, die passenden
// Knoepfe, technische Details aufklappbar, Protokoll. Dazu der Hinweis in der Statusanzeige, wenn ein Speicher nicht
// erreichbar ist (alle Filme dieses Speichers auf einmal fortsetzen).
import SwiftUI
import AppKit
import VTCore

/// Meldungen eines Programms zum Aufklappen (Probleme eines Films, gescheiterte Installation)
struct TechnischeDetails: View {
    let text: String
    @State var offen = false
    init(text: String, offen: Bool = false) { self.text = text; _offen = State(initialValue: offen) }
    var body: some View {
        DisclosureGroup(isExpanded: $offen) {
            ScrollView {
                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .frame(maxHeight: 140)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .environment(\.layoutDirection, .leftToRight)   // Protokolltext ist deutsch/technisch, nie gespiegelt
        } label: {
            Button { withAnimation(.snappy) { offen.toggle() } } label: {
                Text("Technische Details").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(.callout)
    }
}

/// Inhalt einer Problem-Meldung (Blatt, Fehleransicht, Auswahl)
public struct ProblemInhalt: View {
    let e: Eintrag
    let p: Problem
    let technikOffen: Bool
    public init(e: Eintrag, p: Problem, technikOffen: Bool = false) { self.e = e; self.p = p; self.technikOffen = technikOffen }
    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label { Text(p.titel).font(.title3.bold()).fixedSize(horizontal: false, vertical: true) }
                icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            Text(e.name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                if !p.warum.isEmpty { zeile("Warum", p.warum) }
                if !p.erhalten.isEmpty { zeile("Erhalten", p.erhalten) }
                if !p.tun.isEmpty { zeile("Was tun", p.tun) }
            }
            if !p.technik.isEmpty {
                TechnischeDetails(text: p.technik, offen: technikOffen)
            }
        }
    }
    func zeile(_ titel: LocalizedStringKey, _ text: String) -> some View {
        GridRow {
            Text(titel).foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// "Abbrechen" im macOS-Sinn (Cancel: nichts tun, die Frage schliessen) - eigener Text, weil der Knopf, der das Kodieren
/// abbricht, in manchen Sprachen anders heisst (ja/zh/ko/hu: dort stand bis 1.3.2 zweimal "Abbruch" nebeneinander)
let abbrechenKnopf = String(localized: "abbrechen.knopf", defaultValue: "Abbrechen", comment: "Knopf: nichts tun und die Frage schliessen (macOS: Cancel)")

/// Knoepfe passend zum Problem (Fortsetzen ist der Hauptknopf, wenn es ihn gibt)
public struct ProblemKnoepfe: View {
    let e: Eintrag
    let m: AppModell
    var danach: () -> Void = {}
    /// Hauptknopf auf der Eingabetaste - nicht, wenn das Fenster schon einen hat (Auswahl: "Alle starten")
    var standardTaste = true
    public init(e: Eintrag, m: AppModell, standardTaste: Bool = true, danach: @escaping () -> Void = {}) {
        self.e = e; self.m = m; self.standardTaste = standardTaste; self.danach = danach
    }
    public var body: some View {
        // passt alles in eine Zeile, eine Zeile; sonst Nebenknoepfe oben, Hauptknoepfe darunter (nie abgeschnitten)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { neben; Spacer(minLength: 8); haupt }
            VStack(alignment: .trailing, spacing: 8) {
                // Nebenknoepfe umbrechend (Bildpruefung 1.3.0: griechische Beschriftungen waren breiter als das Blatt)
                Fluss(abstand: 8) { neben }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { Spacer(minLength: 0); haupt }
            }
        }
        .controlSize(.large)
    }
    var aktionen: [ProblemAktion] { m.aktionen(e) }
    @ViewBuilder var neben: some View {
        if e.protokollPfad != nil { Button("Protokoll zeigen") { m.protokollZeigen(e) }.fixedSize() }
        ForEach(aktionen.filter { ![.fortsetzen, .vonVorn, .erneutAnalysieren, .ersetzen, .beideBehalten].contains($0) }, id: \.self) { x in
            Button(titel(x)) { m.ausfuehren(x, e); danach() }.fixedSize()
        }
    }
    @ViewBuilder var haupt: some View {
        let a = aktionen
        if a.contains(.beideBehalten) {
            // Zieldatei gibt es schon: wie im Finder; hervorgehoben ist das, was nichts loescht
            Button(titel(.ersetzen)) { m.ausfuehren(.ersetzen, e); danach() }.fixedSize()
            Button(titel(.beideBehalten)) { m.ausfuehren(.beideBehalten, e); danach() }
                .buttonStyle(.borderedProminent).keyboardShortcut(standardTaste ? .defaultAction : nil).fixedSize()
        } else if let h = a.first(where: { [.fortsetzen, .vonVorn, .erneutAnalysieren].contains($0) }) {
            if a.contains(.vonVorn) && h == .fortsetzen { Button(titel(.vonVorn)) { m.ausfuehren(.vonVorn, e); danach() }.fixedSize() }
            Button(titel(h)) { m.ausfuehren(h, e); danach() }
                .buttonStyle(.borderedProminent).keyboardShortcut(standardTaste ? .defaultAction : nil).fixedSize()
        }
    }
    func titel(_ a: ProblemAktion) -> LocalizedStringKey {
        switch a {
        case .fortsetzen: return "Fortsetzen"
        case .vonVorn: return "Von vorn beginnen"
        case .erneutAnalysieren: return "Erneut analysieren"
        case .zielAendern: return "Zielordner ändern …"
        case .imFinder: return "Im Finder zeigen"
        case .ausListe: return "Aus der Liste nehmen"
        case .ersetzen: return "Ersetzen"
        case .beideBehalten: return "Beide behalten"
        case .zielAbbrechen: return "abbrechen.knopf"
        }
    }
}

/// Blatt mit der ganzen Meldung (Klick auf einen Film mit Problem in der Liste)
public struct ProblemBlatt: View {
    let e: Eintrag
    @Bindable var m: AppModell
    public init(e: Eintrag, m: AppModell) { self.e = e; self.m = m }
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let p = e.stand.problem {
                ProblemInhalt(e: e, p: p)
                ProblemKnoepfe(e: e, m: m) { m.problemBlattID = nil }
            } else {
                Text("Das Problem ist erledigt.").foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("Schließen") { m.problemBlattID = nil }.keyboardShortcut(.cancelAction) }
        }
        .padding(24).frame(width: 560)
    }
}

/// Hinweis in der Statusanzeige: Speicher nicht erreichbar, n Filme warten - alle auf einmal fortsetzen
struct SpeicherHinweis: View {
    @Bindable var m: AppModell
    var body: some View {
        ForEach(m.wartendeSpeicher, id: \.kennung) { s in
            HStack(spacing: 10) {
                Label(String(localized: "„\(s.name)“ ist nicht erreichbar – \(s.anzahl) Filme warten"), systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Fortsetzen") { m.speicherFortsetzen(s.kennung) }.buttonStyle(.borderedProminent)
            }
        }
    }
}
