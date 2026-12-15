import SwiftUI

/// Renders a parsed `ArchDiagram` either as color-coded whiteboard shapes on a Canvas
/// or as aligned Unicode ASCII (for quick copy-paste or terminal/text readability).
struct DiagramBlock: View {
    let diagram: ArchDiagram
    let raw: String
    @Local private var showASCII = false

    var body: some View {
        let layout = diagram.layout()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("ARCHITECTURE").overlayEyebrow()
                Text("▭ Svc  ⛁ DB  ◇ LB  ⬡ Queue  ◯ Cache")
                    .font(.system(size: 9.5))
                    .foregroundStyle(OV.dim)
                    .lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    modeButton("Visual", active: !showASCII) { showASCII = false }
                    modeButton("ASCII", active: showASCII) { showASCII = true }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.05)))
                CopyIconButton(text: diagram.ascii(), tip: "Copy ASCII diagram")
            }

            if showASCII {
                ScrollView(.horizontal) {
                    Text(diagram.ascii())
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(red: 0.86, green: 0.9, blue: 0.98))
                        .textSelection(.enabled)
                        .padding(8)
                }
            } else {
                ScrollView(.horizontal) {
                    Canvas { context, _ in
                        drawEdges(layout.edges, in: &context)
                        drawNodes(layout.nodes, in: &context)
                    }
                    .frame(width: layout.size.width, height: layout.size.height)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OV.hairline))
    }

    private func modeButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: active ? .semibold : .medium))
            .foregroundStyle(active ? OV.text : OV.dim)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(active ? Color.white.opacity(0.14) : .clear))
    }

    private func drawEdges(_ edges: [ArchDiagram.PlacedEdge], in context: inout GraphicsContext) {
        let strokeColor = Color.white.opacity(0.42)
        for placed in edges {
            var path = Path()
            path.move(to: placed.start)
            if placed.isCurved {
                path.addCurve(to: placed.end, control1: placed.control1, control2: placed.control2)
            } else {
                path.addLine(to: placed.end)
            }
            let style: StrokeStyle = placed.edge.style == .dashed
                ? StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [4.5, 3.5])
                : StrokeStyle(lineWidth: 1.4, lineCap: .round)
            context.stroke(path, with: .color(strokeColor), style: style)

            let endTangentFrom = placed.isCurved ? placed.control2 : placed.start
            drawArrowHead(from: endTangentFrom, to: placed.end, color: strokeColor, in: &context)
            if placed.edge.style == .bidirectional {
                let startTangentFrom = placed.isCurved ? placed.control1 : placed.end
                drawArrowHead(from: startTangentFrom, to: placed.start, color: strokeColor, in: &context)
            }

            if let label = placed.edge.label, !label.isEmpty {
                let resolved = context.resolve(
                    Text(label)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.85))
                )
                let textSize = resolved.measure(in: CGSize(width: 120, height: 20))
                let pill = CGRect(
                    x: placed.labelPoint.x - textSize.width / 2 - 4,
                    y: placed.labelPoint.y - textSize.height / 2 - 1.5,
                    width: textSize.width + 8,
                    height: textSize.height + 3
                )
                context.fill(Path(roundedRect: pill, cornerRadius: 4), with: .color(Color(white: 0.08).opacity(0.92)))
                context.draw(resolved, at: placed.labelPoint, anchor: .center)
            }
        }
    }

    private func drawArrowHead(from: CGPoint, to: CGPoint, color: Color, in context: inout GraphicsContext) {
        let angle = atan2(to.y - from.y, to.x - from.x)
        let len: CGFloat = 7
        let spread: CGFloat = 0.45
        let p1 = CGPoint(x: to.x - len * cos(angle - spread), y: to.y - len * sin(angle - spread))
        let p2 = CGPoint(x: to.x - len * cos(angle + spread), y: to.y - len * sin(angle + spread))
        var head = Path()
        head.move(to: to)
        head.addLine(to: p1)
        head.addLine(to: p2)
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }

    private func drawNodes(_ nodes: [ArchDiagram.PlacedNode], in context: inout GraphicsContext) {
        for placed in nodes {
            let tint = color(for: placed.node.shape)
            let rect = placed.frame
            drawShape(placed.node.shape, in: rect, tint: tint, context: &context)

            let hInset: CGFloat = (placed.node.shape == .gateway || placed.node.shape == .queue) ? 16 : 12
            let dbNudge: CGFloat = placed.node.shape == .database ? 3 : 0
            let innerWidth = max(40, rect.width - hInset * 2)
            let hasSub = placed.node.sublabel.map { !$0.isEmpty } ?? false

            let titleLines = wrappedResolvedLines(
                placed.node.label,
                maxWidth: innerWidth,
                maxLines: 2,
                font: .system(size: 11, weight: .semibold),
                color: OV.text,
                in: context
            )
            let titleCenterY = (hasSub ? rect.midY - 7 : rect.midY) + dbNudge
            let lineHeight: CGFloat = 13
            let totalTitleH = CGFloat(titleLines.count) * lineHeight
            for (idx, line) in titleLines.enumerated() {
                let y = titleCenterY - totalTitleH / 2 + lineHeight * (CGFloat(idx) + 0.5)
                context.draw(line, at: CGPoint(x: rect.midX, y: y), anchor: .center)
            }

            if let sub = placed.node.sublabel, !sub.isEmpty {
                let subText = context.resolve(
                    Text(sub)
                        .font(.system(size: 9))
                        .foregroundStyle(OV.dim)
                )
                context.draw(subText, at: CGPoint(x: rect.midX, y: rect.midY + 10 + dbNudge), anchor: .center)
            }
        }
    }

    private func wrappedResolvedLines(
        _ text: String,
        maxWidth: CGFloat,
        maxLines: Int,
        font: Font,
        color: Color,
        in context: GraphicsContext
    ) -> [GraphicsContext.ResolvedText] {
        func resolve(_ s: String) -> GraphicsContext.ResolvedText {
            context.resolve(Text(s).font(font).foregroundStyle(color))
        }
        let full = resolve(text)
        if full.measure(in: CGSize(width: 1000, height: 40)).width <= maxWidth || maxLines <= 1 {
            return [full]
        }
        let words = text.split(separator: " ").map(String.init)
        guard words.count > 1 else { return [full] }
        var lines: [String] = []
        var current = words[0]
        for word in words.dropFirst() {
            let candidate = "\(current) \(word)"
            if resolve(candidate).measure(in: CGSize(width: 1000, height: 40)).width <= maxWidth || lines.count + 1 >= maxLines {
                current = candidate
            } else {
                lines.append(current)
                current = word
            }
        }
        lines.append(current)
        return lines.map(resolve)
    }

    private func drawShape(_ shape: ArchDiagram.Shape, in rect: CGRect, tint: Color, context: inout GraphicsContext) {
        let fill = tint.opacity(0.16)
        let stroke = tint.opacity(0.82)

        switch shape {
        case .database:
            let capH: CGFloat = 10
            let body = Path { p in
                p.move(to: CGPoint(x: rect.minX, y: rect.minY + capH / 2))
                p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - capH / 2))
                p.addCurve(
                    to: CGPoint(x: rect.maxX, y: rect.maxY - capH / 2),
                    control1: CGPoint(x: rect.minX, y: rect.maxY + 2),
                    control2: CGPoint(x: rect.maxX, y: rect.maxY + 2)
                )
                p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + capH / 2))
                p.addCurve(
                    to: CGPoint(x: rect.minX, y: rect.minY + capH / 2),
                    control1: CGPoint(x: rect.maxX, y: rect.minY - 2),
                    control2: CGPoint(x: rect.minX, y: rect.minY - 2)
                )
                p.closeSubpath()
            }
            context.fill(body, with: .color(fill))
            context.stroke(body, with: .color(stroke), lineWidth: 1.3)
            let topEllipse = Path(ellipseIn: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: capH))
            context.fill(topEllipse, with: .color(tint.opacity(0.22)))
            context.stroke(topEllipse, with: .color(stroke), lineWidth: 1.2)

        case .gateway:
            let cut: CGFloat = 12
            let path = Path { p in
                p.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
                p.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
                p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                p.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
                p.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
                p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
                p.closeSubpath()
            }
            context.fill(path, with: .color(fill))
            context.stroke(path, with: .color(stroke), lineWidth: 1.3)

        case .queue:
            let cut: CGFloat = 9
            let path = Path { p in
                p.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
                p.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
                p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + cut))
                p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cut))
                p.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
                p.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
                p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - cut))
                p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cut))
                p.closeSubpath()
            }
            context.fill(path, with: .color(fill))
            context.stroke(path, with: .color(stroke), lineWidth: 1.3)
            var leftBar = Path()
            leftBar.move(to: CGPoint(x: rect.minX + cut, y: rect.minY + 3))
            leftBar.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY - 3))
            context.stroke(leftBar, with: .color(stroke.opacity(0.65)), lineWidth: 1.1)

        case .cache:
            let pill = Path(roundedRect: rect, cornerRadius: rect.height / 2)
            context.fill(pill, with: .color(fill))
            context.stroke(pill, with: .color(stroke), lineWidth: 1.3)

        case .client:
            let rounded = Path(roundedRect: rect, cornerRadius: 12)
            context.fill(rounded, with: .color(fill))
            context.stroke(rounded, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, dash: [5, 3]))

        case .service:
            let box = Path(roundedRect: rect, cornerRadius: 7)
            context.fill(box, with: .color(fill))
            context.stroke(box, with: .color(stroke), lineWidth: 1.3)
        }
    }

    private func color(for shape: ArchDiagram.Shape) -> Color {
        switch shape {
        case .client: OV.you
        case .gateway: OV.them
        case .service: OV.accent
        case .queue: Color(red: 0.72, green: 0.56, blue: 1.0)
        case .cache: Color(red: 0.35, green: 0.88, blue: 0.84)
        case .database: Color(red: 0.28, green: 0.78, blue: 0.88)
        }
    }
}
