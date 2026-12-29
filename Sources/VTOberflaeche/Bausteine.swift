// Bausteine, aus denen die Ansichten bestehen.
import SwiftUI
import AppKit
import VTCore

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

extension View {
    func grauerKasten(_ radius: CGFloat = 10) -> some View {
        background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.secondary.opacity(0.08)))
    }
    func umrandeterKasten() -> some View {
        background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.2)))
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

/// Text des laufenden Schritts eines Eintrags (mit Prozent, wo es einen gibt)
/// Breite der Entrauschen-Segmentleiste mit passgenauen Segmenten, zur Laufzeit von AppKit gemessen (je Sprache anders).
/// Ohne diese Angabe nimmt ViewThatFits die Breite GLEICH breiter Segmente und zeigte fast ueberall das Menue, obwohl die
/// Leiste passte (08.12.: gemessen de 276, fr 310, ru 345 bei 328 Platz; ru-Ueberstand 17 px deckte sich mit dem Bild).
@MainActor func leistenBreite(_ texte: [String]) -> CGFloat {
    let c = NSSegmentedControl(labels: texte, trackingMode: .selectOne, target: nil, action: nil)
    c.segmentDistribution = .fit
    return c.fittingSize.width
}
