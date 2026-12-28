// Ansichten der App (SwiftUI, macOS 26+). Ein Fenster, das je nach Zustand umschaltet.
import SwiftUI
import AppKit
import VTCore

/// Fensterinhalt ohne Werkzeugleiste (vtvorschau rendert ihn direkt; die Werkzeugleiste braucht ein echtes Fenster)
public struct Hauptinhalt: View {
    @Bindable var m: AppModell
    public init(modell: AppModell) { m = modell }
    public var body: some View {
        Group {
            switch m.zustand {
            case .pruefe: ProgressView("Werkzeuge werden geprüft …").frame(width: 520, height: 260)
            case .fehlt, .installiere: WerkzeugAnsicht(m: m)
            case .bereit: LeerAnsicht(m: m)
            case .analysiere: AnalyseLaeuft(m: m)
            case .auswahl: AuswahlAnsicht(m: m)
            case .kodiere: StatusAnsicht(m: m)
            case .fertig: FertigAnsicht(m: m)
            case .fehler: FehlerAnsicht(m: m)
            }
        }
        // Klick auf einen Film mit Problem: ganze Meldung mit Knoepfen
        .sheet(isPresented: Binding(get: { m.problemBlattEintrag != nil }, set: { if !$0 { m.problemBlattID = nil } })) {
            if let e = m.problemBlattEintrag { ProblemBlatt(e: e, m: m) }
        }
        .alert(m.entfernenFrageEintrag.map { String(localized: "„\($0.name)“ aus der Liste nehmen? Der Zwischenstand wird gelöscht.") } ?? "",
               isPresented: Binding(get: { m.entfernenFrageEintrag != nil }, set: { if !$0 { m.entfernenFrageID = nil } })) {
            Button("Aus der Liste nehmen", role: .destructive) { if let e = m.entfernenFrageEintrag { m.entfernen(e) }; m.entfernenFrageID = nil }
            Button(abbrechenKnopf, role: .cancel) { m.entfernenFrageID = nil }
        }
        .alert("Das hat nicht geklappt", isPresented: Binding(get: { m.meldung != nil }, set: { if !$0 { m.meldung = nil } })) {
            Button("OK", role: .cancel) { m.meldung = nil }
        } message: { Text(m.meldung ?? "") }
        .alert("Dein Mac hat einen neuen Chip", isPresented: Binding(get: { m.chipFrage != nil }, set: { if !$0 { m.chipFrage = nil } }), presenting: m.chipFrage) { c in
            Button("Auf GitHub teilen …") { m.chipMelden(c) }
            Button("Nicht teilen", role: .cancel) {}
        } message: { c in ChipFrageText(chip: c.chip) }
    }
}

/// Text der Frage "Messwert teilen?"
public struct ChipFrageText: View {
    let chip: String
    public init(chip: String) { self.chip = chip }
    public var body: some View {
        Text("RefineOwl kennt den \(chip) noch nicht und hat sein Tempo gemessen. Teilst du den Wert, müssen andere Macs mit diesem Chip nicht mehr messen.\n\nEs öffnet sich eine ausgefüllte Seite auf GitHub mit Chip, macOS-Version, Bildgröße und Tempo. Zum Abschicken brauchst du ein GitHub-Konto, der Eintrag ist öffentlich.")
    }
}

public struct Hauptansicht: View {
    @Bindable var m: AppModell
    public init(modell: AppModell) { m = modell }

    public var body: some View {
        Hauptinhalt(modell: m)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { m.quelleWaehlen() } label: {
                    Label(m.liste.isEmpty ? String(localized: "Quelle wählen …") : String(localized: "Filme hinzufügen …"), systemImage: "film")
                }
                    .disabled(!m.kannHinzufuegen)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in   // ein oder mehrere Filme / Ordner
            guard !urls.isEmpty, m.kannHinzufuegen else { return false }
            m.hinzufuegen(urls); return true
        }
        .navigationTitle(m.istListe ? String(localized: "RefineOwl · \(m.liste.count) Filme")
                         : m.zustand == .kodiere || m.zustand == .auswahl ? (m.quelle?.lastPathComponent ?? "RefineOwl") : "RefineOwl")
    }
}

// --- Bausteine ---------------------------------------------------------------------------------------------------

struct Chip: View {
    let text: String
    let hdr: Bool
    var body: some View {
        Text(text).font(.callout.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 3)
            .foregroundStyle(hdr ? Color.accentColor : Color.primary)
            .background(Capsule().fill(hdr ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.10)))
            .overlay(Capsule().strokeBorder(hdr ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.25)))
    }
}

struct Feld: View {
    let titel: LocalizedStringKey
    let unter: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(titel).fontWeight(.semibold)
            if let u = unter { Text(u).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct Panel<Inhalt: View>: View {
    @ViewBuilder let inhalt: Inhalt
    var body: some View {
        inhalt.padding(16)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.secondary.opacity(0.2)))
    }
}


/// Prozent in der Schreibweise des Systems (42 %, %42, 42%)
/// Ganze Prozent, abgerundet: "100 %" steht erst da, wenn wirklich alles fertig ist (bis 1.4.4 wurde ab 99,5 % aufgerundet - eine
/// lange Liste zeigte die letzten anderthalb Minuten "100 %")
func prozent(_ x: Double) -> String {
    ((min(1, max(0, x)) * 100 + 1e-6).rounded(.down) / 100).formatted(.percent.precision(.fractionLength(0)))
}

/// Fliesslayout: Elemente nebeneinander, bei Platzmangel naechste Zeile
struct Fluss: Layout {
    var abstand: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, zeile: CGFloat = 0, breite: CGFloat = 0
        for s in subviews {
            let g = s.sizeThatFits(.unspecified)
            if x > 0 && x + g.width > maxW { y += zeile + abstand; x = 0; zeile = 0 }
            x += g.width + abstand; zeile = max(zeile, g.height); breite = max(breite, x - abstand)
        }
        return CGSize(width: min(breite, maxW), height: y + zeile)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, zeile: CGFloat = 0
        for s in subviews {
            let g = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + g.width > bounds.maxX { y += zeile + abstand; x = bounds.minX; zeile = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(g))
            x += g.width + abstand; zeile = max(zeile, g.height)
        }
    }
}

// --- Werkzeuge fehlen / Installation --------------------------------------------------------------------------

struct WerkzeugAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(m.zustand == .installiere ? String(localized: "Werkzeuge werden installiert") : String(localized: "Es fehlen Werkzeuge"),
                  systemImage: "wrench.and.screwdriver")
                .font(.title2.bold())
            Text("RefineOwl braucht diese Programme. Solange etwas fehlt, lässt sich keine Quelle wählen.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)   // sonst abgeschnitten
            Panel {
                VStack(spacing: 6) {
                    zeile("Homebrew", !m.brewFehlt)
                    ForEach(m.werkzeuge.indices, id: \.self) { i in zeile(m.werkzeuge[i].name, m.werkzeuge[i].vorhanden) }
                }
            }
            if m.zustand == .installiere {
                HStack { ProgressView().controlSize(.small); Text(m.installZeilen.last ?? "…").lineLimit(4).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(); Button("Abbrechen") { m.installAbbrechen() } }
            } else {
                if m.brewFehlt {
                    Text("Fehlt Homebrew selbst, öffnet die App dessen offiziellen Installer. Der Mac fragt einmal nach deinem Passwort.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let f = m.installFehler {
                    Text(f).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if let d = m.installDetails, !d.isEmpty { TechnischeDetails(text: d) }
                }
                HStack { Spacer(); Button("Jetzt installieren") { m.installieren() }.buttonStyle(.borderedProminent).controlSize(.large) }
            }
        }
        .padding(24).frame(width: 520)
    }
    func zeile(_ name: String, _ da: Bool) -> some View {
        HStack {
            Text(name)
            Spacer()
            Label(da ? String(localized: "vorhanden") : String(localized: "fehlt"), systemImage: da ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(da ? .green : .red).fontWeight(.semibold)
        }
    }
}

// --- Leer: Quelle waehlen ----------------------------------------------------------------------------------------

struct LeerAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Filme hierher ziehen").font(.title2.bold())
            Text("oder").foregroundStyle(.secondary)
            Button("Quelle wählen …") { m.quelleWaehlen() }.buttonStyle(.borderedProminent).controlSize(.large)
            Text("Einen Film, mehrere oder ganze Ordner – MKV oder MP4 mit HEVC oder H.264").font(.callout).foregroundStyle(.secondary)
        }
        .frame(width: 600, height: 340)
        .background(RoundedRectangle(cornerRadius: 16).strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6])).foregroundStyle(.secondary.opacity(0.5)))
        .padding(24)
    }
}

struct AnalyseLaeuft: View {
    @Bindable var m: AppModell
    var body: some View {
        VStack(spacing: 14) {
            // Fortschritt der Analyse: Balken ueber alle Teilschritte + was gerade passiert
            ProgressView(value: m.gewaehlt?.analyseAnteil ?? 0).frame(width: 360)
            Text(m.quelle?.lastPathComponent ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
            Text(m.gewaehlt?.analyseText ?? "").foregroundStyle(.secondary).monospacedDigit()
            if let e = m.gewaehlt { Button("Abbrechen") { m.entfernen(e) }.padding(.top, 6) }
        }
        .frame(width: 600, height: 340).padding(24)
    }
}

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

extension View {
    func grauerKasten(_ radius: CGFloat = 10) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.secondary.opacity(0.08)))
    }
    func umrandeterKasten() -> some View {
        background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.2)))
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
            optionen()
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

    /// analysierte Filme der gezeigten Aufloesung - fuer sie gelten die Regler
    var analysiert: [Eintrag] { m.liste.filter { e in !e.stand.erledigt && e.info.map { m.geltend(Aufloesung($0.quellW, $0.quellH)) == m.ansicht } ?? false } }

    func optionen() -> some View {
        let info = m.gewaehlt?.info
        let liste = m.istListe
        let mitBalken = analysiert.filter { $0.info!.hatBalken }.count
        let dvKandidaten = analysiert.filter { $0.info!.dvAnzeigen }
        return Panel {
            VStack(alignment: .leading, spacing: 12) {
                PresetWahl(m: m)
                Divider()
                Toggle(isOn: $m.balkenWeg) {
                    Feld(titel: "Schwarze Balken entfernen",
                         unter: liste ? String(localized: "Balken erkannt: \(mitBalken) von \(analysiert.count)")
                             : info.map { $0.hatBalken ? balkenText($0) : String(localized: "keine Balken erkannt") } ?? "")
                }
                .toggleStyle(.checkbox).disabled(!liste && !(info?.hatBalken ?? false))
                Divider()
                if liste ? !dvKandidaten.isEmpty : (info?.dvAnzeigen ?? false) {
                    Toggle(isOn: $m.dvHinzu) {
                        Feld(titel: "Dolby Vision hinzufügen",
                             unter: liste ? String(localized: "möglich: \(dvKandidaten.filter { $0.info!.dvMoeglich }.count) von \(analysiert.count) (HDR10 ohne Dolby Vision)")
                                 : !(info?.dvMoeglich ?? false) ? String(localized: "nicht möglich: der Quelle fehlen die Mastering-Werte")
                                 : (info?.hdr10plus ?? false) ? String(localized: "aus HDR10+ und eigener Messung") : String(localized: "aus eigener Messung"))
                    }
                    .toggleStyle(.checkbox).disabled(!liste && !(info?.dvMoeglich ?? false))
                    Divider()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Entrauschen").fontWeight(.semibold)
                    // Segmentleiste; passt sie in der Sprache nicht in den Kasten (z. B. Russisch), das Aufklappmenue.
                    // Massstab ist die von AppKit gemessene Breite mit passgenauen Segmenten (leistenBreite).
                    let stufen = Stufe.einfache + (m.gewaehltesPreset(m.ansicht).stufe == .eigene ? [.eigene] : [])
                    ViewThatFits(in: .horizontal) {
                        Picker("Entrauschen", selection: $m.stufe) {
                            ForEach(stufen, id: \.self) { Text(stufeName($0)).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(idealWidth: leistenBreite(stufen.map { stufeName($0) }))
                        Picker("Entrauschen", selection: $m.stufe) {
                            ForEach(stufen, id: \.self) { Text(stufeName($0)).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                    }
                    .disabled(!filterMoeglich)
                    Text(!filterMoeglich ? String(localized: "Dieser Mac hat Apples Rauschfilter nicht – es wird ohne Entrauschen kodiert.") : liste ? entrauschenTextListe() : info.map { entrauschenText($0) } ?? "").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Zielordner").fontWeight(.semibold)
                    HStack {
                        Text(m.zielOrdner?.path ?? String(localized: "neben der Quelle")).font(m.zielOrdner == nil ? .callout : .callout.monospaced()).lineLimit(1).truncationMode(.head)
                            .help(m.zielOrdner?.path ?? String(localized: "neben der Quelle"))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .grauerKasten(6)
                        Button("Ändern …") { m.zielWaehlen() }
                    }
                    Toggle(isOn: Binding(get: { m.alsStandard }, set: { m.standardSetzen($0) })) {
                        Feld(titel: "Als Standardordner merken", unter: String(localized: "bleibt gewählt, bis du einen anderen nimmst"))
                    }
                    .toggleStyle(.checkbox)
                    let hinweise = m.liste.filter { $0.zielHinweis != nil && !$0.stand.erledigt }
                    // Zieldatei gibt es schon (gewaehlter Film): gleich hier fragen - Ersetzen / Beide behalten / Abbrechen
                    if let e = m.gewaehlt, e.zielHinweis != nil, e.zielHinweisArt == .zielVorhanden, !e.stand.erledigt, !e.zielFrageAus,
                       let z = e.zielDatei {
                        ZielFrage(e: e, m: m, name: z.lastPathComponent)
                    }
                    // mit "Abbrechen" geschlossen: Hinweis bleibt, ein Klick darauf stellt die Frage wieder (ohne Antwort kein Start)
                    if let e = m.gewaehlt, e.zielFrageAus, e.zielHinweisArt == .zielVorhanden, !e.stand.erledigt, let h = e.zielHinweis {
                        Button { e.zielFrageAus = false } label: {
                            Label(h, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if !liste, let h = m.gewaehlt?.zielHinweis, m.gewaehlt?.zielHinweisArt != .zielVorhanden {
                        Label(h, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if liste && !hinweise.isEmpty {
                        Label(String(localized: "\(hinweise.count) Filme werden übersprungen – \(hinweise[0].zielHinweis!)"),
                              systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let w = (liste ? m.liste.first(where: { $0.zielWarnung != nil && !$0.stand.erledigt }) : m.gewaehlt)?.zielWarnung {
                        Label(w, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack {
                    if liste {
                        Text(String(localized: "\(m.startbar.count) Filme")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(liste ? String(localized: "Alle starten") : String(localized: "Kodieren")) { m.alleStarten() }
                        .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(m.startbar.isEmpty)
                }
                .padding(.top, 4)
            }
        }
        .frame(width: 360)
    }

    /// Entrauschen mit fester Staerke (alles ausser Auto) - gleich fuer einen Film und die Liste
    var festeStaerkeText: String {
        let s = m.stufe.staerke ?? m.einstellung(m.ansicht).eigeneStaerke
        switch m.stufe {
        case .aus: return String(localized: "Ohne Entrauschen – nur kodieren")
        case .leicht: return String(localized: "Stärke \(komma(s)) – wie NLMeans Light")
        case .mittel: return String(localized: "Stärke \(komma(s)) – etwa wie NLMeans Strong")
        case .stark: return String(localized: "Stärke \(komma(s, 1)) – für sehr verrauschte Filme")
        case .auto, .eigene: return String(localized: "Stärke \(komma(s))")
        }
    }

    func entrauschenTextListe() -> String {
        let st = analysiert.map { $0.staerke }
        switch m.stufe {
        case .auto:
            guard let lo = st.min(), let hi = st.max() else { return String(localized: "Auto: wird je Film gemessen") }
            return lo == hi ? String(localized: "Auto: je Film gemessen – Stärke \(komma(lo))")
                : String(localized: "Auto: je Film gemessen – Stärke \(komma(lo)) bis \(komma(hi))")
        default: return festeStaerkeText
        }
    }

    func balkenText(_ i: FilmInfo) -> String {
        let (ob, un, li, re) = (i.balken.oben, i.balken.unten, i.balken.links, i.balken.rechts)
        var t: [String] = []
        if ob > 0 { t.append(String(localized: "oben \(ob) px")) }
        if un > 0 { t.append(String(localized: "unten \(un) px")) }
        if li > 0 { t.append(String(localized: "links \(li) px")) }
        if re > 0 { t.append(String(localized: "rechts \(re) px")) }
        let liste = ListFormatter.localizedString(byJoining: t), bild = bildmass(i.quellW - li - re, i.quellH - ob - un)
        return String(localized: "erkannt: \(liste) → \(bild)")
    }

    func entrauschenText(_ i: FilmInfo) -> String {
        switch m.stufe {
        case .auto:
            guard let r = i.rauschIndex else { return String(localized: "Auto: zu wenig auswertbare Bilder, Stärke \(komma(m.staerke))") }
            return i.klasse1080 ? String(localized: "Auto: Rauschwert \(komma(r)) (Full HD) → Stärke \(komma(m.staerke))")
                : String(localized: "Auto: Rauschwert \(komma(r)) → Stärke \(komma(m.staerke))")
        default: return festeStaerkeText
        }
    }
}

/// Oben im Kasten: Aufloesung (nur wenn mehrere in der Liste sind) und das Preset, das fuer sie gilt
struct PresetWahl: View {
    @Bindable var m: AppModell
    @Environment(\.openSettings) var openSettings
    var body: some View {
        let g = m.gruppen, a = m.ansicht, p = m.gewaehltesPreset(a), geaendert = m.geaendert(a)
        VStack(alignment: .leading, spacing: 8) {
            if g.count > 1 {
                let lang = g.map { punktZeile([$0.aufloesung.name, String(localized: "\($0.anzahl) Filme")]) }, kurz = g.map { $0.aufloesung.name }
                let wahl = Binding(get: { m.ansicht }, set: { m.ansicht = $0 })
                ViewThatFits(in: .horizontal) {
                    ForEach([lang, kurz], id: \.self) { texte in
                        Picker("Auflösung", selection: wahl) { ForEach(g.indices, id: \.self) { i in Text(texte[i]).tag(g[i].aufloesung) } }
                            .pickerStyle(.segmented).labelsHidden().frame(idealWidth: leistenBreite(texte))
                    }
                }
            }
            HStack(spacing: 8) {
                Text("Preset").fontWeight(.semibold)
                Spacer(minLength: 8)
                Menu {
                    Picker("Preset", selection: Binding(get: { p.id }, set: { m.presetWaehlen($0, a) })) {
                        ForEach(m.presets(m.geltend(a))) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                    if geaendert { Button("Änderungen zurücksetzen") { m.presetZuruecksetzen(a) } }
                    Divider()
                    Button("Presets bearbeiten …") {
                        m.bearbeitetesPreset = p.id; m.reiter = .presets
                        openSettings()
                    }
                } label: {
                    Text(geaendert ? String(localized: "\(p.name) (geändert)") : p.name).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 250, alignment: .trailing)
            }
            Text(m.einstellung(a).kurz).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// --- Status waehrend des Kodierens -------------------------------------------------------------------------------

struct StatusAnsicht: View {
    @Bindable var m: AppModell
    var body: some View {
        if m.istListe { ListenStatus(m: m) } else { EinzelStatus(m: m) }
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

/// Aufklappbarer Bereich: die ganze Titelzeile klappt auf und zu, nicht nur der kleine Pfeil
struct Klappbereich<Inhalt: View>: View {
    let titel: Text
    @Binding var offen: Bool
    @ViewBuilder let inhalt: () -> Inhalt
    var body: some View {
        DisclosureGroup(isExpanded: $offen, content: inhalt) {
            Button { withAnimation(.snappy) { offen.toggle() } } label: {
                titel.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .fontWeight(.semibold)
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

/// Text des laufenden Schritts eines Eintrags (mit Prozent, wo es einen gibt)
/// Breite der Entrauschen-Segmentleiste mit passgenauen Segmenten, zur Laufzeit von AppKit gemessen (je Sprache anders).
/// Ohne diese Angabe nimmt ViewThatFits die Breite GLEICH breiter Segmente und zeigte fast ueberall das Menue, obwohl die
/// Leiste passte (08.12.: gemessen de 276, fr 310, ru 345 bei 328 Platz; ru-Ueberstand 17 px deckte sich mit dem Bild).
@MainActor func leistenBreite(_ texte: [String]) -> CGFloat {
    let c = NSSegmentedControl(labels: texte, trackingMode: .selectOne, target: nil, action: nil)
    c.segmentDistribution = .fit
    return c.fittingSize.width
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

// --- Liste (Auswahl, Status, Fertig) ----------------------------------------------------------------------------

enum ListenModus { case auswahl, status, fertig }

/// vtvorschau: ImageRenderer zeichnet keinen ScrollView-Inhalt -> dieselben Zeilen ohne ScrollView (nur zur Pruefung)
public enum Pruefschalter { nonisolated(unsafe) public static var ohneScrollen = false }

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
                Group {
                    if Pruefschalter.ohneScrollen { zeilen(eintraege).frame(height: hoehe, alignment: .top).clipped() }
                    else { ScrollView { zeilen(eintraege) }.frame(height: hoehe) }
                }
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
    var body: some View {
        if Pruefschalter.ohneScrollen { inhalt } else { mitBedienung }   // ImageRenderer zeichnet Ziehen/Menue nicht
    }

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

    var mitBedienung: some View {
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
            if e.protokollPfad != nil { Button("Protokoll im Finder zeigen") { m.protokollZeigen(e) } }
            if let z = e.ergebnisZiel { Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([z]) } }
            if entfernbar { Button("Aus der Liste nehmen") { m.entfernenMitFrage(e) } }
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

    var entfernbar: Bool { e.stand == .analyse || e.stand == .bereit || e.stand.erledigt }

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
