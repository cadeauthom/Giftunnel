import SwiftUI

/// Tunnel life cycle drawn for the Help tab (ARCHITECTURE §4). The arrow colour says where
/// the move comes from: you, Giftunnel, or an event; dashed arrows go back to Off.
/// No two arrows cross and no label covers an arrow or a box. Hovering a line of the
/// legend or of the table, or a label, lights its arrows and dims the others.
struct StateDiagram: View {
    struct Node {
        let dot: String
        let name: String
        let center: CGPoint
    }

    enum Kind {
        /// Your click (or command): Start, retry, force start, restart, stop, dismiss.
        case you
        /// Done by Giftunnel itself: ↻ relaunch, ⏻ Auto connect.
        case app
        /// What happened: connected, ssh died, gave up, a system event.
        case event

        var color: Color {
            switch self {
            case .you: Color(red: 0.88, green: 0.32, blue: 0.58)
            case .app: .primary
            case .event: .blue
            }
        }
    }

    struct Edge {
        let from: Int
        let to: Int
        let label: String
        let kind: Kind
        /// Curvature: offset of the curve's middle, perpendicular to the line.
        var bend: CGFloat = 0
        /// A control point of our own, for an arrow going around the boxes.
        var control: CGPoint? = nil
        /// A second control point (cubic curve), for a loop.
        var control2: CGPoint? = nil
        /// Where the label sits along the curve (0 at the start, 1 at the end).
        var labelAt: CGFloat = 0.5
        /// Moves the label off its arrow, beside a bundle of arrows.
        var labelShift: CGFloat = 0
        /// Dashed: back to Off.
        var dashed = false
    }

    /// What the mouse is over: a colour, the dashed arrows, or a word of the arrows.
    enum Focus: Equatable {
        case kind(Kind)
        case dashed
        case term(String)
    }

    /// `State` written out: the `@State` macro of the macOS 26 SDK needs Xcode (see GiftunnelApp).
    private let focusState = State<Focus?>(initialValue: nil)
    private var focus: Focus? { focusState.wrappedValue }

    static let size = CGSize(width: 700, height: 660)
    private static let box = CGSize(width: 112, height: 60)

    private static let stopped = 0, connecting = 1, cut = 2, failed = 3, running = 4
    private static let c = CGPoint(x: 420, y: 330)

    static let nodes: [Node] = [
        Node(dot: "⚪", name: "Off", center: CGPoint(x: 62, y: 330)),
        Node(dot: "🟡", name: "Connecting", center: c),
        Node(dot: "🟠", name: "Cut", center: CGPoint(x: 270, y: 150)),
        Node(dot: "🔴", name: "Failed", center: CGPoint(x: 620, y: 600)),
        Node(dot: "🟢", name: "Running", center: CGPoint(x: 620, y: 60)),
    ]

    static let edges: [Edge] = [
        Edge(from: stopped, to: connecting, label: "start", kind: .you, bend: -28),
        Edge(from: stopped, to: connecting, label: "⏻ at launch", kind: .app),
        Edge(from: connecting, to: stopped, label: "stop", kind: .you, bend: -28, dashed: true),
        Edge(from: connecting, to: running, label: "connected", kind: .event),
        Edge(from: running, to: connecting, label: "♻️ restart", kind: .you, bend: -28, labelAt: 0.55),
        Edge(from: running, to: connecting, label: "↻ relaunch", kind: .app, bend: 28, labelAt: 0.45),
        Edge(from: connecting, to: connecting, label: "♻️ restart", kind: .you,
             control: c + CGVector(dx: 110, dy: -45), control2: c + CGVector(dx: 110, dy: 45)),
        Edge(from: connecting, to: cut, label: "system event", kind: .event, bend: 33, labelAt: 0.6, labelShift: 36),
        Edge(from: cut, to: connecting, label: "💫 retry", kind: .you, bend: 11),
        Edge(from: cut, to: connecting, label: "💢 force", kind: .you, bend: -11, labelAt: 0.45),
        Edge(from: cut, to: connecting, label: "⏻ reconnect", kind: .app, bend: 30, labelAt: 0.32, labelShift: -64),
        Edge(from: cut, to: connecting, label: "↻ relaunch", kind: .app, bend: 56, labelAt: 0.42, labelShift: -60),
        Edge(from: running, to: cut, label: "system event", kind: .event),
        Edge(from: cut, to: stopped, label: "dismiss", kind: .you, dashed: true),
        Edge(from: running, to: stopped, label: "stop", kind: .you, bend: 120, dashed: true),
        Edge(from: connecting, to: failed, label: "gave up", kind: .event, bend: 40, labelAt: 0.55),
        Edge(from: failed, to: connecting, label: "💫 retry", kind: .you, bend: -16),
        Edge(from: failed, to: connecting, label: "💢 force", kind: .you, bend: 16),
        Edge(from: failed, to: connecting, label: "⏻ reconnect", kind: .app, bend: 40, labelAt: 0.55, labelShift: 36),
        Edge(from: running, to: failed, label: "ssh died (no ↻)", kind: .event, bend: -25),
        Edge(from: failed, to: stopped, label: "dismiss", kind: .you, bend: -85, dashed: true),
    ]

    /// The table under the diagram: the words of the arrows, explained, grouped by colour.
    private static let notes: [(title: String, kind: Kind, rows: [(term: String, text: String)])] = [
        ("Your actions", .you, [
            ("start", "Click a ⚪ line, Start all ⏻, or giftunnel start (stops the profile using the same port)"),
            ("stop", "Click a 🟡 / 🟢 line, Stop all, giftunnel stop, or start another profile on the same port; Cancel in the password dialog too (no alert)"),
            ("♻️ restart", "⌥ click a 🟡 / 🟢 line, or giftunnel restart"),
            ("dismiss", "Click a 🟠 / 🔴 line: the alert goes away"),
            ("💫 retry", "⌥ click a 🟠 / 🔴 line, the port being free"),
            ("💢 force", "⌥ click a 🟠 / 🔴 line while another program uses the port: it is asked to quit first"),
        ]),
        ("Giftunnel by itself", .app, [
            ("↻ relaunch", "ssh died on its own and the profile has ↻ Auto restart; after 🟠 network lost, once the network is back"),
            ("⏻ at launch", "When Giftunnel opens, after the network, unless you stopped it last time (Quit is not a stop)"),
            ("⏻ reconnect", "Once per reconnection (network back or changed, wake, unlock, back to this user) and every 10 min"),
        ]),
        ("What happens", .event, [
            ("connected", "The local port accepts connections"),
            ("gave up", "Every host failed, the port is in use, or ↻ relaunched more often than General allows (restart loop)"),
            ("ssh died (no ↻)", "ssh exited on its own, the profile has no ↻ Auto restart"),
            ("system event", "One chosen in General › Cut the tunnels when: sleep, lock, screensaver, user switch, network change; and network lost: ssh died without network, with ↻"),
        ]),
    ]

    /// Width of the legend and table, on the right of the diagram.
    static let legendWidth: CGFloat = 400

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for edge in Self.edges {
                        context.opacity = isLit(edge) ? 1 : 0.15
                        draw(edge, in: &context)
                    }
                }
                ForEach(Self.edges.indices, id: \.self) { i in label(Self.edges[i]) }
                ForEach(Self.nodes.indices, id: \.self) { i in node(i) }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            legend
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                key(.you, "User").hovering(focusState.projectedValue, .kind(.you))
                key(.app, "Automation (↻, ⏻)").hovering(focusState.projectedValue, .kind(.app))
                key(.event, "Event").hovering(focusState.projectedValue, .kind(.event))
                key(.you, "Back to Off", dashed: true).hovering(focusState.projectedValue, .dashed)
            }
            ForEach(Self.notes.indices, id: \.self) { g in
                let group = Self.notes[g]
                Text(group.title).font(.callout.bold()).foregroundStyle(group.kind.color)
                    .padding(.top, 6)
                    .hovering(focusState.projectedValue, .kind(group.kind))
                ForEach(group.rows.indices, id: \.self) { i in
                    let term = group.rows[i].term
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(term).fontWeight(.medium).foregroundStyle(group.kind.color)
                            .frame(width: 92, alignment: .leading)
                        Text(group.rows[i].text).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(group.kind.color.opacity(focus == .term(term) ? 0.15 : 0)))
                    .hovering(focusState.projectedValue, .term(term))
                }
            }
        }
        .font(.caption)
        .frame(width: Self.legendWidth, alignment: .leading)
    }

    /// Whether an arrow stays lit for the current focus (all of them without one).
    private func isLit(_ edge: Edge) -> Bool {
        switch focus {
        case nil: return true
        case .kind(let kind): return edge.kind == kind && !edge.dashed
        case .dashed: return edge.dashed
        case .term(let term):
            if edge.label == term { return true }
            // A move into Connecting: its outcomes too, to show the whole workflow.
            let intoConnecting = Self.edges.contains {
                $0.label == term && $0.to == Self.connecting && $0.from != Self.connecting
            }
            return intoConnecting && edge.from == Self.connecting && Self.outcomes.contains(edge.label)
        }
    }

    /// What follows a start: the arrows out of Connecting lit with a move into it.
    private static let outcomes: Set<String> = ["connected", "gave up"]

    /// Whether a box stays lit: an end of a lit arrow (all of them without a focus).
    private func isLit(_ node: Int) -> Bool {
        focus == nil || Self.edges.contains { isLit($0) && ($0.from == node || $0.to == node) }
    }

    private func node(_ index: Int) -> some View {
        let node = Self.nodes[index]
        return VStack(spacing: 2) {
            Text(node.dot).font(.system(size: 22))
            Text(node.name).font(.callout.weight(.semibold))
        }
        .frame(width: Self.box.width, height: Self.box.height)
        .background(RoundedRectangle(cornerRadius: 12).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .opacity(isLit(index) ? 1 : 0.35)
        .position(node.center)
    }

    private func label(_ edge: Edge) -> some View {
        Text(edge.label)
            .font(.caption.weight(.medium))
            .foregroundStyle(edge.kind.color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.background))
            .overlay(Capsule().strokeBorder(edge.kind.color.opacity(0.5)))
            .opacity(isLit(edge) ? 1 : 0.25)
            .hovering(focusState.projectedValue, .term(edge.label))
            .position(Self.point(of: edge, at: edge.labelAt) + CGVector(dx: edge.labelShift, dy: 0))
    }

    private func key(_ kind: Kind, _ text: String, dashed: Bool = false) -> some View {
        HStack(spacing: 5) {
            Path { p in p.move(to: CGPoint(x: 0, y: 5)); p.addLine(to: CGPoint(x: 22, y: 5)) }
                .stroke(kind.color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : []))
                .frame(width: 22, height: 10)
            Text(text).foregroundStyle(.secondary)
        }
    }

    /// The point of the edge's curve at `t` (0 at the start, 1 at the end).
    private static func point(of edge: Edge, at t: CGFloat) -> CGPoint {
        let (s, c1, c2, e) = curve(edge), u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * s.x + b * c1.x + c * c2.x + d * e.x,
                       y: a * s.y + b * c1.y + c * c2.y + d * e.y)
    }

    /// The edge's curve as a cubic: start / end on the box borders facing the control
    /// points (one control point of a quadratic curve gives both cubic ones).
    private static func curve(_ edge: Edge) -> (start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint) {
        let a = nodes[edge.from].center, b = nodes[edge.to].center
        let control = edge.control ?? {
            let dx = b.x - a.x, dy = b.y - a.y
            let length = max(1, hypot(dx, dy))
            return CGPoint(x: (a.x + b.x) / 2 - dy / length * edge.bend * 2,
                           y: (a.y + b.y) / 2 + dx / length * edge.bend * 2)
        }()
        if let control2 = edge.control2 {
            return (exit(from: a, toward: control), control, control2, exit(from: b, toward: control2))
        }
        let start = exit(from: a, toward: control), end = exit(from: b, toward: control)
        // The same curve written as a cubic.
        return (start,
                CGPoint(x: start.x + 2 / 3 * (control.x - start.x), y: start.y + 2 / 3 * (control.y - start.y)),
                CGPoint(x: end.x + 2 / 3 * (control.x - end.x), y: end.y + 2 / 3 * (control.y - end.y)),
                end)
    }

    /// Where a line from a box's center toward `target` leaves the box, plus a small gap.
    private static func exit(from center: CGPoint, toward target: CGPoint) -> CGPoint {
        let dx = target.x - center.x, dy = target.y - center.y
        let length = max(1, hypot(dx, dy))
        let ux = dx / length, uy = dy / length
        let halfW = box.width / 2 + 5, halfH = box.height / 2 + 5
        let t = min(abs(ux) > 0.01 ? halfW / abs(ux) : .infinity,
                    abs(uy) > 0.01 ? halfH / abs(uy) : .infinity)
        return CGPoint(x: center.x + ux * t, y: center.y + uy * t)
    }

    private func draw(_ edge: Edge, in context: inout GraphicsContext) {
        let (start, control1, control, end) = Self.curve(edge)
        let color = edge.kind.color
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: control1, control2: control)
        context.stroke(path, with: .color(color),
                       style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: edge.dashed ? [5, 4] : []))

        // Arrowhead along the curve's end tangent.
        let tx = end.x - control.x, ty = end.y - control.y
        let tl = max(1, hypot(tx, ty))
        let t = CGPoint(x: tx / tl, y: ty / tl)
        let n = CGPoint(x: -t.y, y: t.x)
        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - t.x * 10 + n.x * 5, y: end.y - t.y * 10 + n.y * 5))
        head.addLine(to: CGPoint(x: end.x - t.x * 10 - n.x * 5, y: end.y - t.y * 10 - n.y * 5))
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }
}

private extension View {
    /// Sets `focus` to `value` while the mouse is over the view.
    func hovering(_ focus: Binding<StateDiagram.Focus?>, _ value: StateDiagram.Focus) -> some View {
        contentShape(Rectangle()).onHover { inside in
            if inside {
                focus.wrappedValue = value
            } else if focus.wrappedValue == value {
                focus.wrappedValue = nil
            }
        }
    }
}

private extension CGPoint {
    static func + (point: CGPoint, offset: CGVector) -> CGPoint {
        CGPoint(x: point.x + offset.dx, y: point.y + offset.dy)
    }
}
