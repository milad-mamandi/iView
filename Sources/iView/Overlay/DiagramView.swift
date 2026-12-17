import SwiftUI

/// Renders a parsed `ArchDiagram` either as color-coded whiteboard shapes on a Canvas
/// or as aligned Unicode ASCII (for quick copy-paste or terminal/text readability).
struct DiagramBlock: View {
    let diagram: ArchDiagram
    var selectable: Bool = true
    @Local private var showASCII = false
    @Local private var fitToWidth = true
    @Local private var containerWidth: CGFloat = 460

    var body: some View {
        let layout = diagram.layout()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("ARCHITECTURE").overlayEyebrow()
                Text("◌ Client  ▭ Svc  ⬡ LB  ▯ Queue  ◯ Cache  ⛁ DB")
                    .font(.system(size: 9.5))
                    .foregroundStyle(OV.dim)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !showASCII && layout.size.width > containerWidth - 16 {
                    Button(fitToWidth ? "Fit" : "100%") { fitToWidth.toggle() }
                        .chip()
                        .accessibilityLabel(fitToWidth ? "Show diagram at 100% scale" : "Fit diagram to width")
                        .tip(fitToWidth ? "Scaled to fit panel width; click for 100%" : "Full scale; click to fit width")
                }
                HStack(spacing: 2) {
                    Button("Visual") { showASCII = false }.segmentTab(selected: !showASCII)
                    Button("ASCII") { showASCII = true }.segmentTab(selected: showASCII)
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(OV.well))
                CopyIconButton(text: diagram.ascii(), tip: "Copy ASCII diagram")
            }

            if showASCII {
                ScrollView(.horizontal) {
                    Text(diagram.ascii())
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(red: 0.86, green: 0.9, blue: 0.98))
                        .textSelectionIf(selectable)
                        .padding(8)
                }
            } else {
                let scale: CGFloat = fitToWidth ? min(1.0, max(0.55, (containerWidth - 16) / max(1, layout.size.width))) : 1.0
                ScrollView(.horizontal) {
                    Canvas { context, _ in
                        context.scaleBy(x: scale, y: scale)
                        drawEdges(layout.edges, layoutSize: layout.size, in: &context)
                        drawNodes(layout.nodes, in: &context)
                    }
                    .frame(width: layout.size.width * scale, height: layout.size.height * scale)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Architecture diagram: \(diagram.nodes.map(\.label).joined(separator: ", "))")
                }
            }
        }
        .padding(8)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OV.hairline))
    }

    private func drawEdges(_ edges: [ArchDiagram.PlacedEdge], layoutSize: CGSize, in context: inout GraphicsContext) {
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
                let rawPill = CGRect(
                    x: placed.labelPoint.x - textSize.width / 2 - 4,
                    y: placed.labelPoint.y - textSize.height / 2 - 1.5,
                    width: textSize.width + 8,
                    height: textSize.height + 3
                )
                let clampedX = max(4, min(max(4, layoutSize.width - rawPill.width - 4), rawPill.minX))
                let clampedY = max(4, min(max(4, layoutSize.height - rawPill.height - 4), rawPill.minY))
                let pill = CGRect(x: clampedX, y: clampedY, width: rawPill.width, height: rawPill.height)
                context.fill(Path(roundedRect: pill, cornerRadius: 4), with: .color(Color(white: 0.08).opacity(0.92)))
                context.draw(resolved, at: CGPoint(x: pill.midX, y: pill.midY), anchor: .center)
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
            let lineHeight: CGFloat = 12.5
            let titleH = CGFloat(titleLines.count) * lineHeight
            let subH: CGFloat = hasSub ? 11 : 0
            let gap: CGFloat = hasSub ? 3 : 0
            let totalH = titleH + gap + subH
            let startY = rect.midY + dbNudge - totalH / 2

            let clipRect = rect.insetBy(dx: max(6, hInset - 4), dy: 3)
            context.drawLayer { layer in
                layer.clip(to: Path(clipRect))
                var y = startY
                for line in titleLines {
                    layer.draw(line, at: CGPoint(x: rect.midX, y: y + lineHeight / 2), anchor: .center)
                    y += lineHeight
                }
                if let sub = placed.node.sublabel, !sub.isEmpty {
                    let subText = truncatedToWidth(
                        sub,
                        maxWidth: innerWidth,
                        font: .system(size: 9),
                        color: OV.dim,
                        in: layer
                    )
                    layer.draw(subText, at: CGPoint(x: rect.midX, y: y + gap + subH / 2), anchor: .center)
                }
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
        func width(_ s: String) -> CGFloat {
            context.resolve(Text(s).font(font).foregroundStyle(color))
                .measure(in: CGSize(width: 1000, height: 40)).width
        }
        if width(text) <= maxWidth || maxLines <= 1 {
            return [truncatedToWidth(text, maxWidth: maxWidth, font: font, color: color, in: context)]
        }
        let words = text.split(separator: " ").map(String.init)
        guard words.count > 1 else {
            return [truncatedToWidth(text, maxWidth: maxWidth, font: font, color: color, in: context)]
        }
        var lines: [String] = []
        var current = words[0]
        for word in words.dropFirst() {
            let candidate = "\(current) \(word)"
            if width(candidate) <= maxWidth {
                current = candidate
            } else if lines.count + 1 < maxLines {
                lines.append(current)
                current = word
            } else {
                current = candidate
            }
        }
        lines.append(current)
        return lines.map { truncatedToWidth($0, maxWidth: maxWidth, font: font, color: color, in: context) }
    }

    private func truncatedToWidth(
        _ text: String,
        maxWidth: CGFloat,
        font: Font,
        color: Color,
        in context: GraphicsContext
    ) -> GraphicsContext.ResolvedText {
        func resolve(_ s: String) -> GraphicsContext.ResolvedText {
            context.resolve(Text(s).font(font).foregroundStyle(color))
        }
        let full = resolve(text)
        if full.measure(in: CGSize(width: 1000, height: 40)).width <= maxWidth {
            return full
        }
        var trimmed = text
        while trimmed.count > 1 {
            trimmed.removeLast()
            let candidate = resolve(trimmed.trimmingCharacters(in: .whitespaces) + "…")
            if candidate.measure(in: CGSize(width: 1000, height: 40)).width <= maxWidth {
                return candidate
            }
        }
        return resolve("…")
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
        case .cache: Color(red: 0.30, green: 0.88, blue: 0.68)
        case .database: Color(red: 0.44, green: 0.66, blue: 1.0)
        }
    }
}
