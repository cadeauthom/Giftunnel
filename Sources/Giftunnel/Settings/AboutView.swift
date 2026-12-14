import AppKit
import SwiftUI
import GiftunnelCore

/// Settings › About: icon, name, version and where the name comes from.
struct AboutView: View {
    private var version: String {
        "Version \(AppVersion.text(of: Bundle.main.infoDictionary) ?? "?")"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                VStack(spacing: 4) {
                    Text("Giftunnel").font(.largeTitle.weight(.semibold))
                    Text("SSH tunnels from your menu bar.").foregroundStyle(.secondary)
                    Text(version).font(.callout).foregroundStyle(.secondary)
                }
                NameDiagram()
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
                    legend("gift", .first, Text("A gift, hence the icon. Also a nod to the author's name."))
                    legend("G·if·tunnel", .second, Text(acronym) + paragraph(": a menu bar interface for SSH SOCKS tunnels (`ssh\u{00A0}-D`)."))
                    legend("gif", .third, paragraph("The generic tunnel interface of macOS and BSD (`man\u{00A0}4\u{00A0}gif`)."))
                    legend("tun", .third, paragraph("The IP tunnel interface of Unix, `utun` on macOS."))
                }
                .frame(maxWidth: 520, alignment: .leading)
            }
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }

    /// "Graphical interface tunnel", its G, i, f and tunnel in green.
    private var acronym: AttributedString {
        let parts: [(String, Bool)] = [("G", true), ("raphical ", false), ("i", true), ("nter", false),
                                       ("f", true), ("ace ", false), ("tunnel", true)]
        return parts.reduce(into: AttributedString()) { text, part in
            var piece = AttributedString(part.0)
            if part.1 { piece.foregroundColor = NameDiagram.color }
            text += piece
        }
    }

    private func legend(_ word: String, _ tier: NameDiagram.Tier, _ text: Text) -> some View {
        GridRow {
            Text(word).fontWeight(.semibold).foregroundStyle(NameDiagram.color.opacity(tier.opacity))
                .gridColumnAlignment(.trailing)
            text.foregroundStyle(tier == .third ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Text with Markdown inline code.
    private func paragraph(_ markdown: String) -> Text {
        Text((try? AttributedString(markdown: markdown)) ?? AttributedString(markdown))
    }
}

/// "Giftunnel" written once, with braces showing the words it merges, by importance:
/// gift above (thicker, bigger); G, if and tunnel below ("Graphical interface tunnel");
/// then gif and tun (thin, pale). Green of the app icon.
struct NameDiagram: View {
    static let color = Color(red: 0.20, green: 0.70, blue: 0.40)

    enum Tier {
        case first, second, third

        var lineWidth: CGFloat { switch self { case .first: 3; case .second: 2; case .third: 1.5 } }
        var font: Font {
            switch self {
            case .first: .title3.weight(.bold)
            case .second: .callout.weight(.semibold)
            case .third: .caption.weight(.medium)
            }
        }
        var opacity: Double { self == .third ? 0.6 : 1 }
    }

    private struct Brace {
        let word: String
        let range: ClosedRange<Int>
        let tier: Tier
    }

    private let letters = Array("Giftunnel")
    private let cell: CGFloat = 30
    private let above = Brace(word: "gift", range: 0...3, tier: .first)
    private let below: [[Brace]] = [
        [Brace(word: "", range: 0...0, tier: .second), Brace(word: "if", range: 1...2, tier: .second),
         Brace(word: "tunnel", range: 3...8, tier: .second)],
        [Brace(word: "gif", range: 0...2, tier: .third), Brace(word: "tun", range: 3...5, tier: .third)],
    ]

    var body: some View {
        VStack(spacing: 3) {
            brace(above, tipsDown: true)
            HStack(spacing: 0) {
                ForEach(letters.indices, id: \.self) { i in
                    Text(String(letters[i])).frame(width: cell)
                }
            }
            .font(.system(size: 32, weight: .semibold, design: .monospaced))
            ForEach(below.indices, id: \.self) { row in
                ZStack(alignment: .leading) {
                    ForEach(below[row].indices, id: \.self) { i in brace(below[row][i], tipsDown: false) }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Giftunnel: gift; graphical interface tunnel; gif and tun")
    }

    /// A brace under (or over) the letters of its range, its word in the middle (none for
    /// the single G: a plain stroke).
    private func brace(_ brace: Brace, tipsDown: Bool) -> some View {
        let color = Self.color.opacity(brace.tier.opacity)
        return BraceShape(tipsDown: tipsDown)
            .stroke(color, style: StrokeStyle(lineWidth: brace.tier.lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: cell * CGFloat(brace.range.count) - 6, height: 14)
            .overlay {
                if !brace.word.isEmpty {
                    Text(brace.word).font(brace.tier.font).foregroundStyle(color)
                        .padding(.horizontal, 3)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            .offset(x: cell * CGFloat(brace.range.lowerBound) + 3)
            .frame(width: cell * CGFloat(letters.count), alignment: .leading)
    }
}

/// A flat brace: a line with its two ends bent toward the letters.
private struct BraceShape: Shape {
    let tipsDown: Bool

    func path(in rect: CGRect) -> Path {
        let y = rect.midY, tip = tipsDown ? rect.maxY : rect.minY, bend: CGFloat = 6
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: tip))
        path.addQuadCurve(to: CGPoint(x: rect.minX + bend, y: y), control: CGPoint(x: rect.minX, y: y))
        path.addLine(to: CGPoint(x: rect.maxX - bend, y: y))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: tip), control: CGPoint(x: rect.maxX, y: y))
        return path
    }
}
