// Liste der Filme (Auswahl, Status, Fertig).
import SwiftUI
import AppKit
import VTCore

// --- Liste (Auswahl, Status, Fertig) ----------------------------------------------------------------------------

enum ListenModus { case auswahl, status, fertig }

struct ListenAnsicht: View {
    @Bindable var m: AppModell
    let modus: ListenModus
    var gewaehlt: Binding<UUID?>? = nil
    var knapp = false   // Status mit offenen Details: nur drei Zeilen (Fenster passt aufs MacBook)
    static let zeilenHoehe: CGFloat = 46
    @FocusState private var tastatur: Bool
    /// Zeile, auf der die Pfeiltasten stehen (Status, Fertig); in der Auswahl ist das der gewaehlte Film selbst
    @State private var marke: UUID?
    @State private var markeZeigen = false   // erst ab der ersten Pfeiltaste; mit der Maus sieht die Liste aus wie immer
    var body: some View {
        let alle = m.liste.filter { modus == .status ? m.passt($0, m.filter) : true }
        // Fertig: Probleme zuerst, damit man sie sieht
        let eintraege = modus == .fertig ? alle.filter { $0.stand.istProblem } + alle.filter { !$0.stand.istProblem } : alle
        let gesamt = m.liste.compactMap { $0.analyse?.fakten?.dauer }.reduce(0, +)
        // was man als markiert sieht: die Zeile der Pfeiltasten, sonst die angeklickte
        let zeigt = tastatur && markeZeigen ? markiert : gewaehlt?.wrappedValue
        let sichtbar = eintraege.contains { $0.id == zeigt } ? zeigt : nil
        let maxH: CGFloat = modus == .auswahl ? 230 : knapp ? 3 * ListenAnsicht.zeilenHoehe : 280
        VStack(alignment: .leading, spacing: 6) {
            if modus == .auswahl {
                let angaben = punktZeile([String(localized: "\(m.liste.count) Filme")] + (gesamt > 0 ? [dauerText(gesamt)] : []))
                HStack(spacing: 0) {
                    Text("Liste").fontWeight(.semibold)
                    Text(" · " + angaben).foregroundStyle(.secondary)
                }
            }
            ScrollViewReader { proxy in
                let hoehe = min(maxH, max(ListenAnsicht.zeilenHoehe, CGFloat(eintraege.count) * ListenAnsicht.zeilenHoehe))
                ScrollView { zeilen(eintraege) }.frame(height: hoehe)
                // Pfeiltasten waehlen, Leertaste oeffnet wie ein Klick. Nicht die Eingabetaste: die gehoert dem Hauptknopf
                .focusable().focusEffectDisabled().focused($tastatur)
                .onKeyPress(.upArrow) { bewegen(-1, eintraege, proxy) }
                .onKeyPress(.downArrow) { bewegen(1, eintraege, proxy) }
                .onKeyPress(.space) {
                    guard modus != .auswahl, let e = eintraege.first(where: { $0.id == marke }) else { return .ignored }
                    waehlen(e); return .handled
                }
                .onChange(of: m.aktuell?.id) { _, id in   // Liste springt mit zum laufenden Film
                    if modus == .status, let id = id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            .umrandeterKasten()
            if modus == .auswahl {
                Text("Reihenfolge durch Ziehen ändern · weitere Filme oder Ordner einfach aufs Fenster ziehen")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: sichtbar, initial: true) { _, id in if modus != .auswahl { m.markiertID = id } }   // fuer Cmd-Backspace
        .onDisappear { if modus != .auswahl { m.markiertID = nil } }
    }
    func zeilen(_ eintraege: [Eintrag]) -> some View {
        VStack(spacing: 0) {
            ForEach(eintraege) { e in
                ListenZeile(e: e, m: m, modus: modus, istGewaehlt: istGewaehlt(e), hatTastatur: tastatur && markeZeigen && markiert == e.id) {
                    tastatur = true; markeZeigen = false; marke = e.id; waehlen(e)
                }
                    .id(e.id)
                if e.id != eintraege.last?.id { Divider() }
            }
        }
    }
    var markiert: UUID? { modus == .auswahl ? m.gewaehlt?.id : marke }
    func bewegen(_ um: Int, _ eintraege: [Eintrag], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !eintraege.isEmpty else { return .ignored }
        let stelle = eintraege.firstIndex { $0.id == markiert }.map { min(max($0 + um, 0), eintraege.count - 1) }
        let e = eintraege[stelle ?? (um > 0 ? 0 : eintraege.count - 1)]
        if modus == .auswahl { waehlen(e) } else { marke = e.id }
        markeZeigen = true
        proxy.scrollTo(e.id)
        return .handled
    }
    func istGewaehlt(_ e: Eintrag) -> Bool {
        switch modus {
        case .auswahl: return m.gewaehlt?.id == e.id
        case .status: return gewaehlt?.wrappedValue == e.id
        case .fertig: return false
        }
    }
    func waehlen(_ e: Eintrag) {
        switch modus {
        case .auswahl:
            m.auswahlID = e.id
            if let i = e.info { m.ansicht = m.geltend(Aufloesung(i.quellW, i.quellH)) }   // Kasten rechts zeigt, was fuer diesen Film gilt
        case .status:
            if e.stand.istProblem { m.problemBlattID = e.id; return }   // Problem: Meldung mit Knoepfen
            gewaehlt?.wrappedValue = gewaehlt?.wrappedValue == e.id ? nil : e.id
        case .fertig: if e.stand.istProblem { m.problemBlattID = e.id } else { m.protokollZeigen(e) }
        }
    }
}

struct ListenZeile: View {
    let e: Eintrag
    let m: AppModell
    let modus: ListenModus
    let istGewaehlt: Bool
    let hatTastatur: Bool
    let waehlen: () -> Void
    var inhalt: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol.0).foregroundStyle(symbol.1).frame(width: 18).accessibilityHidden(true)   // Stand steht rechts als Text
            VStack(alignment: .leading, spacing: 1) {
                Text(e.name).lineLimit(1).truncationMode(.middle).fontWeight(e.stand == .kodieren ? .semibold : .regular)
                Text(unterzeile).font(.callout).foregroundStyle(e.stand.istProblem || e.quelleBlieb ? Color.orange : Color.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Text(rechts).font(.callout).monospacedDigit()
                .foregroundStyle(e.zielHinweis != nil && !e.stand.erledigt ? Color.orange : e.stand == .kodieren ? Color.primary : Color.secondary)
                .fixedSize()
            if modus == .auswahl && entfernbar {
                Button { m.entfernenMitFrage(e) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("aus der Liste nehmen")
                    .accessibilityLabel(Text("Aus der Liste nehmen"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: ListenAnsicht.zeilenHoehe)
        .background(istGewaehlt ? Color.accentColor.opacity(0.14) : Color.clear)
        .overlay { if hatTastatur { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1.5).padding(2) } }
        .contentShape(Rectangle())
    }

    var body: some View {
        inhalt
        .onTapGesture { waehlen() }
        // VoiceOver: eine Zeile = ein Schalter; Entfernen und Umsortieren als Aktionen
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(e.name))
        .accessibilityValue(Text(punktZeile([unterzeile, rechts].filter { !$0.isEmpty })))
        .accessibilityAddTraits(istGewaehlt ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { waehlen() }
        .accessibilityActions {
            if entfernbar { Button("Aus der Liste nehmen") { m.entfernenMitFrage(e) } }
            if modus == .auswahl, let i = m.liste.firstIndex(where: { $0.id == e.id }), i > 0 { Button("Nach oben") { m.verschieben(e.id, vor: m.liste[i - 1].id) } }
        }
        .help(hilfe)
        .contextMenu {
            if entfernbar { Button("Aus der Liste nehmen") { m.entfernenMitFrage(e) } }
            let knoepfe = m.aktionen(e)   // Film mit Problem: dieselben Knoepfe wie in der Meldung
            if knoepfe.contains(.fortsetzen) { Button("Fortsetzen") { m.ausfuehren(.fortsetzen, e) } }
            if knoepfe.contains(.vonVorn) { Button("Von vorn beginnen") { m.ausfuehren(.vonVorn, e) } }
            Divider()
            if let z = e.ergebnisZiel { Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([z]) } }
            if e.protokollPfad != nil { Button("Protokoll im Finder zeigen") { m.protokollZeigen(e) } }
        }
        .draggable(e.id.uuidString)
        .dropDestination(for: String.self) { texte, _ in   // Zeile gezogen -> umsortieren; Datei gezogen -> hinzufuegen
            guard let t = texte.first else { return false }
            if let id = UUID(uuidString: t) { m.verschieben(id, vor: e.id); return true }
            let u = t.hasPrefix("file://") ? URL(string: t) : t.hasPrefix("/") ? URL(fileURLWithPath: t) : nil
            if let u = u { m.hinzufuegen([u]); return true }
            return false
        }
    }

    var entfernbar: Bool { !e.wirdEntfernt }   // in jedem Stand (bis 1.8.2 nicht, solange der Film in Arbeit war)

    var symbol: (String, Color) {
        switch e.stand {
        case .analyse: return ("hourglass", .secondary)
        case .bereit: return ("circle", .secondary)
        case .einlesen: return ("arrow.down.circle", .accentColor)
        case .vorbereitet: return ("arrow.down.circle.fill", .teal)
        case .kodieren: return ("circle.inset.filled", .accentColor)
        case .kodiert, .abschluss: return ("gearshape.fill", .accentColor)
        case .fertig: return ("checkmark.circle.fill", .green)
        case .problem: return ("exclamationmark.triangle.fill", .orange)
        }
    }

    var unterzeile: String {
        if let p = e.stand.problem { return p.titel }   // echte Ursache in Kurzform; Klick zeigt die ganze Meldung
        if e.stand == .analyse { return e.analyseText }
        if e.quelleBlieb { return quelleBliebText }
        guard let i = e.info else { return "" }
        let res = i.aufloesung.components(separatedBy: " · ").first ?? i.aufloesung
        let fmt = i.formate.filter { $0.1 }.map { $0.0 }
        return punktZeile([res] + (fmt.isEmpty ? ["SDR"] : fmt) + [i.dauer])
    }

    var rechts: String {
        let pct = prozent(e.lauf.schrittAnteil)
        switch e.stand {
        case .analyse: return String(localized: "Analyse")
        case .bereit:
            if e.zielHinweis != nil {
                switch e.zielHinweisArt {
                case .nichtErreichbar: return String(localized: "Zielordner nicht erreichbar")
                case .zielUngeeignet: return String(localized: "Zielordner ungeeignet")
                default: return String(localized: "Ziel gibt es schon")
                }
            }
            return modus == .auswahl ? (e.staerke == 0 ? String(localized: "ohne Entrauschen") : String(localized: "Stärke \(komma(e.staerke))"))
                : String(localized: "wartet")
        case .einlesen:   // nach dem Einlesen folgt noch das Sichern ohne eigene Prozente (bis 1.4.4 stand dann "einlesen 0 %" da)
            return e.lauf.schritt == .einlesen ? String(localized: "einlesen \(pct)") : String(localized: "wird eingelesen")
        case .vorbereitet: return String(localized: "vorbereitet")
        case .kodieren: return e.lauf.schritt == .tempo ? String(localized: "Tempo messen \(pct)") : String(localized: "kodiert \(pct)")
        case .kodiert: return String(localized: "wartet auf Abschluss")
        case .abschluss:
            switch e.lauf.schritt {
            case .dvErzeugen?: return "Dolby Vision"
            case .einsetzen?: return String(localized: "einsetzen")
            case .zusammensetzen?: return String(localized: "zusammensetzen")
            case .pruefen?: return String(localized: "prüfen")
            case .verschieben?: return String(localized: "verschieben \(pct)")
            default: return String(localized: "Abschluss")
            }
        case .fertig: return punktZeile([ByteCountFormatter.string(fromByteCount: e.ergebnisBytes, countStyle: .decimal), dauerText(e.ergebnisSekunden)])
        case .problem: return String(localized: "Problem")
        }
    }

    var hilfe: String {
        if let p = e.stand.problem { return [p.titel, p.warum].filter { !$0.isEmpty }.joined(separator: "\n") }
        return e.zielHinweis ?? e.quelle.path
    }
}

/// Papierkorb gewuenscht, aber das Laufwerk der Quelle hat keinen (oft bei Netzlaufwerken): die Quelle bleibt, geloescht wird nie
let quelleBliebText = String(localized: "Quelle liegt noch am alten Ort – sie ließ sich nicht in den Papierkorb legen")
