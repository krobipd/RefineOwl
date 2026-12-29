// Kasten rechts in der Auswahl: Preset, Balken, Dolby Vision, Entrauschen, Zielordner, Start.
import SwiftUI
import AppKit
import VTCore

struct EinstellungsKasten: View {
    @Bindable var m: AppModell
    private var liste: Bool { m.istListe }
    private var info: FilmInfo? { m.gewaehlt?.info }

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                PresetWahl(m: m)
                Divider()
                balken
                Divider()
                dolbyVision
                entrauschen
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    zielordner
                    zielHinweise
                }
                start
            }
        }
        .frame(width: 360)
    }

    /// analysierte Filme der gezeigten Aufloesung - fuer sie gelten die Regler
    var analysiert: [Eintrag] { m.liste.filter { e in !e.stand.erledigt && e.info.map { m.geltend(Aufloesung($0.quellW, $0.quellH)) == m.ansicht } ?? false } }

    // --- Teile des Kastens ---------------------------------------------------------------------------------------

    private var balken: some View {
        Toggle(isOn: $m.balkenWeg) {
            Feld(titel: "Schwarze Balken entfernen",
                 unter: liste ? String(localized: "Balken erkannt: \(analysiert.filter { $0.info!.hatBalken }.count) von \(analysiert.count)")
                     : info.map { $0.hatBalken ? balkenText($0) : String(localized: "keine Balken erkannt") } ?? "")
        }
        .toggleStyle(.checkbox).disabled(!liste && !(info?.hatBalken ?? false))
    }

    /// nur bei HDR10 ohne Dolby Vision
    @ViewBuilder private var dolbyVision: some View {
        let dvKandidaten = analysiert.filter { $0.info!.dvAnzeigen }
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
    }

    private var entrauschen: some View {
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
    }

    @ViewBuilder private var zielordner: some View {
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
    }

    /// Frage bei vorhandener Zieldatei, sonst Hinweise zum Zielordner
    @ViewBuilder private var zielHinweise: some View {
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

    private var start: some View {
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

    // --- Texte -------------------------------------------------------------------------------------------------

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
