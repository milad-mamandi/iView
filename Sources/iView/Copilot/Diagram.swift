import CoreGraphics
import Foundation

/// Lightweight whiteboard architecture diagram parsed from ```diagram fenced blocks
/// and rendered as native shapes (or aligned Unicode ASCII) in the overlay.
struct ArchDiagram: Equatable, Sendable {
    static let promptGrammar = "`(Client)`, `<LB/Gateway>`, `[Service]`, `((Cache/CDN))`, `{{Queue}}`, `[(DB)]`, `->` sync, `-->` async, `<->` bidirectional, `: label`"

    enum Shape: String, CaseIterable, Equatable, Sendable {
        case client, gateway, service, queue, cache, database

        var asciiGlyph: String {
            switch self {
            case .client, .cache: "◯"
            case .gateway: "◇"
            case .service: "▭"
            case .queue: "⬡"
            case .database: "⛁"
            }
        }
    }

    enum EdgeStyle: Equatable, Sendable {
        case solid, dashed, bidirectional
    }

    struct Node: Identifiable, Equatable, Sendable {
        var id: String
        var label: String
        var shape: Shape
        var sublabel: String?
    }

    struct Edge: Identifiable, Equatable, Sendable {
        var id: Int
        var from: String
        var to: String
        var label: String?
        var style: EdgeStyle
    }

    struct PlacedNode: Identifiable, Equatable, Sendable {
        var id: String { node.id }
        var node: Node
        var frame: CGRect
        var layer: Int
        var row: Int
    }

    struct PlacedEdge: Identifiable, Equatable, Sendable {
        var id: Int { edge.id }
        var edge: Edge
        var start: CGPoint
        var end: CGPoint
        var control1: CGPoint
        var control2: CGPoint
        var labelPoint: CGPoint
        var isCurved: Bool
    }

    enum Orientation: Equatable, Sendable {
        case horizontal, vertical
    }

    struct Layout: Equatable, Sendable {
        var orientation: Orientation
        var size: CGSize
        var nodes: [PlacedNode]
        var edges: [PlacedEdge]
    }

    var nodes: [Node]
    var edges: [Edge]

    // MARK: Parsing

    private struct ArrowToken {
        var range: Range<String.Index>
        var style: EdgeStyle
        var inlineLabel: String?
    }

    static func parse(_ raw: String) -> ArchDiagram? {
        var nodesByID: [String: Node] = [:]
        var nodeOrder: [String] = []
        var edges: [Edge] = []

        func upsertNode(_ parsed: Node, explicitShape: Bool) -> String {
            if var existing = nodesByID[parsed.id] {
                if explicitShape && existing.shape == .service && parsed.shape != .service {
                    existing.shape = parsed.shape
                }
                if existing.sublabel == nil, let sub = parsed.sublabel {
                    existing.sublabel = sub
                }
                if parsed.label != parsed.id && (existing.label == existing.id || explicitShape) {
                    existing.label = parsed.label
                }
                nodesByID[parsed.id] = existing
            } else {
                nodesByID[parsed.id] = parsed
                nodeOrder.append(parsed.id)
            }
            return parsed.id
        }

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("```") || line.hasPrefix("#") || line.hasPrefix("//") {
                continue
            }

            let arrows = findArrows(in: line)
            if arrows.isEmpty {
                // Allow standalone node declarations like `[API | Go]` or `[(Postgres)]`
                if isBracketedNodeToken(line) {
                    let parsed = parseNodeToken(line)
                    _ = upsertNode(parsed.node, explicitShape: parsed.explicitShape)
                }
                continue
            }

            var segments: [String] = []
            var cursor = line.startIndex
            for arrow in arrows {
                segments.append(String(line[cursor..<arrow.range.lowerBound]))
                cursor = arrow.range.upperBound
            }
            var tail = String(line[cursor...])
            var trailingLabel: String?
            if let extracted = splitTrailingEdgeLabel(tail) {
                tail = extracted.nodePart
                trailingLabel = extracted.label
            }
            segments.append(tail)

            guard segments.count == arrows.count + 1 else { continue }
            let trimmedSegments = segments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard trimmedSegments.allSatisfy({ !$0.isEmpty }) else { continue }

            let segmentIDs = trimmedSegments.map { seg -> String in
                let parsed = parseNodeToken(seg)
                return upsertNode(parsed.node, explicitShape: parsed.explicitShape)
            }

            for (idx, arrow) in arrows.enumerated() {
                let label = arrow.inlineLabel ?? (idx == arrows.count - 1 ? trailingLabel : nil)
                edges.append(Edge(
                    id: edges.count,
                    from: segmentIDs[idx],
                    to: segmentIDs[idx + 1],
                    label: label,
                    style: arrow.style
                ))
            }
        }

        let orderedNodes = nodeOrder.compactMap { nodesByID[$0] }
        guard orderedNodes.count >= 2, !edges.isEmpty else { return nil }
        return ArchDiagram(nodes: orderedNodes, edges: edges)
    }

    private struct DelimiterDepth {
        var paren = 0, bracket = 0, brace = 0, angle = 0
        var sawDelimiter = false

        var isTopLevel: Bool { paren == 0 && bracket == 0 && brace == 0 && angle == 0 }

        mutating func update(for ch: Character, remaining: Substring) -> Bool {
            switch ch {
            case "(": paren += 1; sawDelimiter = true
            case ")": paren = max(0, paren - 1); return paren == 0
            case "[": bracket += 1; sawDelimiter = true
            case "]": bracket = max(0, bracket - 1); return bracket == 0
            case "{": brace += 1; sawDelimiter = true
            case "}": brace = max(0, brace - 1); return brace == 0
            case "<":
                // Ignore `<` inside `(...)`, `[...]`, `{...}` (e.g. `[API | < 50ms]`), and at top level
                // only open an `<LB>` gateway token when a matching `>` precedes the next arrow.
                if paren == 0 && bracket == 0 && brace == 0, hasClosingAngleBeforeArrow(remaining) {
                    angle += 1; sawDelimiter = true
                }
            case ">":
                if paren == 0 && bracket == 0 && brace == 0 && angle > 0 {
                    angle -= 1; return angle == 0
                }
            default: break
            }
            return false
        }

        private func hasClosingAngleBeforeArrow(_ remaining: Substring) -> Bool {
            for idx in remaining.indices {
                let rest = remaining[idx...]
                if rest.hasPrefix("<->") || rest.hasPrefix("-->") || rest.hasPrefix("->") || rest.hasPrefix("→") {
                    return false
                }
                if remaining[idx] == ">" { return true }
            }
            return false
        }
    }

    private static func findArrows(in line: String) -> [ArrowToken] {
        // Match `<->`, `-->`, `->`, `→` with optional Mermaid-style `|label|`, ignoring arrows inside delimiters.
        var result: [ArrowToken] = []
        var i = line.startIndex
        var depth = DelimiterDepth()

        while i < line.endIndex {
            let ch = line[i]
            if depth.isTopLevel {
                let rest = line[i...]
                let matched: (String, EdgeStyle)? =
                    rest.hasPrefix("<->") ? ("<->", .bidirectional) :
                    rest.hasPrefix("-->") ? ("-->", .dashed) :
                    rest.hasPrefix("->") ? ("->", .solid) :
                    rest.hasPrefix("→") ? ("→", .solid) : nil
                if let (sym, style) = matched {
                    let symEnd = line.index(i, offsetBy: sym.count)
                    var end = symEnd
                    var inlineLabel: String?
                    let afterSym = line[symEnd...].drop { $0 == " " || $0 == "\t" }
                    if afterSym.hasPrefix("|") {
                        let labelStart = line.index(after: afterSym.startIndex)
                        if let closePipe = line[labelStart...].firstIndex(of: "|") {
                            let labelText = String(line[labelStart..<closePipe]).trimmingCharacters(in: .whitespaces)
                            if !labelText.isEmpty { inlineLabel = labelText }
                            end = line.index(after: closePipe)
                        }
                    }
                    result.append(ArrowToken(range: i..<end, style: style, inlineLabel: inlineLabel))
                    i = end
                    continue
                }
            }
            let nextIdx = line.index(after: i)
            _ = depth.update(for: ch, remaining: line[nextIdx...])
            i = nextIdx
        }
        return result
    }

    private static func splitTrailingEdgeLabel(_ raw: String) -> (nodePart: String, label: String?)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var depth = DelimiterDepth()

        for idx in s.indices {
            let ch = s[idx]
            let nextIdx = s.index(after: idx)
            if depth.isTopLevel && ch == ":" {
                let left = String(s[..<idx]).trimmingCharacters(in: .whitespaces)
                let right = String(s[nextIdx...]).trimmingCharacters(in: .whitespaces)
                // Keep explicit leading node IDs like `api:[API Gateway]` or `db:[(Postgres)]` intact.
                if !depth.sawDelimiter, let first = right.first, "[({<".contains(first) {
                    continue
                }
                if !left.isEmpty {
                    return (left, right.isEmpty ? nil : right)
                }
            }
            _ = depth.update(for: ch, remaining: s[nextIdx...])
        }
        return nil
    }

    private static func isBracketedNodeToken(_ token: String) -> Bool {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.hasPrefix("[") && t.hasSuffix("]"))
            || (t.hasPrefix("(") && t.hasSuffix(")"))
            || (t.hasPrefix("{") && t.hasSuffix("}"))
            || (t.hasPrefix("<") && t.hasSuffix(">"))
    }

    private static func parseNodeToken(_ rawToken: String) -> (node: Node, explicitShape: Bool) {
        var t = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        var explicitPrefixID: String?

        // Support `api:[API Gateway]` or `db:[(Postgres)]`
        if let firstBracket = t.firstIndex(where: { "[({<".contains($0) }), firstBracket > t.startIndex {
            let prefix = String(t[..<firstBracket]).trimmingCharacters(in: .whitespaces)
            if prefix.hasSuffix(":") {
                let candidateID = String(prefix.dropLast()).trimmingCharacters(in: .whitespaces)
                if !candidateID.isEmpty {
                    explicitPrefixID = slugify(candidateID)
                    t = String(t[firstBracket...])
                }
            }
        }

        let explicitShapeKind: Shape?
        let inner: String

        if t.hasPrefix("[(") && t.hasSuffix(")]") && t.count >= 4 {
            explicitShapeKind = .database
            inner = String(t.dropFirst(2).dropLast(2))
        } else if t.hasPrefix("((") && t.hasSuffix("))") && t.count >= 4 {
            explicitShapeKind = .cache
            inner = String(t.dropFirst(2).dropLast(2))
        } else if t.hasPrefix("{{") && t.hasSuffix("}}") && t.count >= 4 {
            explicitShapeKind = .queue
            inner = String(t.dropFirst(2).dropLast(2))
        } else if (t.hasPrefix("<") && t.hasSuffix(">")) || (t.hasPrefix("{") && t.hasSuffix("}")) {
            explicitShapeKind = .gateway
            inner = String(t.dropFirst().dropLast())
        } else if t.hasPrefix("(") && t.hasSuffix(")") && t.count >= 2 {
            explicitShapeKind = .client
            inner = String(t.dropFirst().dropLast())
        } else if t.hasPrefix("[") && t.hasSuffix("]") && t.count >= 2 {
            explicitShapeKind = nil
            inner = String(t.dropFirst().dropLast())
        } else {
            explicitShapeKind = nil
            inner = t
        }

        var working = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        var sublabel: String?
        if let pipe = working.firstIndex(of: "|") {
            let sub = String(working[working.index(after: pipe)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sub.isEmpty { sublabel = sub }
            working = String(working[..<pipe]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var inlineID: String?
        var label = working
        if explicitPrefixID == nil, let colon = working.firstIndex(of: ":") {
            let left = String(working[..<colon]).trimmingCharacters(in: .whitespaces)
            let right = String(working[working.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty && !right.isEmpty && !left.contains(" ") {
                inlineID = slugify(left)
                label = right
            }
        }

        let inferred = explicitShapeKind == nil ? inferShape(from: label) : nil
        let shape = explicitShapeKind ?? inferred ?? .service
        let explicitShape = explicitShapeKind != nil || inferred != nil
        let id = explicitPrefixID ?? inlineID ?? slugify(label)
        return (Node(id: id.isEmpty ? label : id, label: label, shape: shape, sublabel: sublabel), explicitShape)
    }

    private static func slugify(_ text: String) -> String {
        let lower = text.lowercased()
        var out = ""
        var prevUnderscore = false
        for ch in lower {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                prevUnderscore = false
            } else if !prevUnderscore && !out.isEmpty {
                out.append("_")
                prevUnderscore = true
            }
        }
        while out.last == "_" { out.removeLast() }
        return out
    }

    private static func inferShape(from text: String) -> Shape? {
        let lower = text.lowercased()
        let words = Set(lower.split { !$0.isLetter && !$0.isNumber }.map(String.init))

        let dbKeywords: Set<String> = [
            "db", "database", "databases", "postgres", "postgresql", "mysql", "dynamo", "dynamodb",
            "mongo", "mongodb", "s3", "blob", "store", "storage", "cassandra", "clickhouse",
            "sql", "sqlite", "rds", "aurora", "spanner", "firestore", "warehouse", "bucket",
        ]
        if !words.isDisjoint(with: dbKeywords) { return .database }

        let cacheKeywords: Set<String> = ["redis", "memcached", "cache", "cdn", "cloudfront", "fastly", "varnish"]
        if !words.isDisjoint(with: cacheKeywords) { return .cache }

        let queueKeywords: Set<String> = [
            "kafka", "sqs", "sns", "rabbitmq", "queue", "queues", "pubsub", "kinesis",
            "eventbridge", "broker", "stream", "streams", "topic", "dlq", "nats", "pulsar",
        ]
        if !words.isDisjoint(with: queueKeywords) || lower.contains("pub/sub") { return .queue }

        let gatewayKeywords: Set<String> = [
            "lb", "alb", "nlb", "gateway", "nginx", "proxy", "router", "waf", "firewall", "ingress", "envoy", "apigw",
        ]
        if !words.isDisjoint(with: gatewayKeywords) || lower.contains("load balancer") { return .gateway }

        let clientKeywords: Set<String> = ["client", "clients", "user", "users", "browser", "mobile", "ios", "android", "webapp"]
        if !words.isDisjoint(with: clientKeywords) || lower.contains("web app") { return .client }

        return nil
    }

    // MARK: Layout

    func layout() -> Layout {
        let layerMap = assignLayers()
        let maxLayer = layerMap.values.max() ?? 0
        let layerCount = maxLayer + 1
        let orientation: Orientation = layerCount <= 5 ? .horizontal : .vertical

        var byLayer: [[Node]] = Array(repeating: [], count: layerCount)
        for node in nodes {
            byLayer[layerMap[node.id] ?? 0].append(node)
        }

        // Barycenter sweeps to minimize edge crossings.
        var rowIndex: [String: Double] = [:]
        for l in 0..<layerCount {
            for (r, n) in byLayer[l].enumerated() { rowIndex[n.id] = Double(r) }
        }
        var incoming: [String: [String]] = [:]
        var outgoing: [String: [String]] = [:]
        for e in edges where e.from != e.to {
            outgoing[e.from, default: []].append(e.to)
            incoming[e.to, default: []].append(e.from)
        }
        let originalRank = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($0.element.id, $0.offset) })

        func sortLayer(_ layerIndex: Int, neighbors: [String: [String]]) {
            byLayer[layerIndex].sort { a, b in
                let avgA = barycenter(neighbors[a.id] ?? [], rowIndex: rowIndex, fallback: Double(originalRank[a.id] ?? 0))
                let avgB = barycenter(neighbors[b.id] ?? [], rowIndex: rowIndex, fallback: Double(originalRank[b.id] ?? 0))
                if avgA != avgB { return avgA < avgB }
                return (originalRank[a.id] ?? 0) < (originalRank[b.id] ?? 0)
            }
            for (r, n) in byLayer[layerIndex].enumerated() { rowIndex[n.id] = Double(r) }
        }

        for _ in 0..<3 {
            for l in 1..<layerCount { sortLayer(l, neighbors: incoming) }
            if layerCount > 1 {
                for l in stride(from: layerCount - 2, through: 0, by: -1) { sortLayer(l, neighbors: outgoing) }
            }
        }

        let maxRows = max(1, byLayer.map(\.count).max() ?? 1)
        let maxChars = nodes.map { max($0.label.count, $0.sublabel?.count ?? 0) }.max() ?? 10
        let padding: CGFloat = 14
        let hasSublabels = nodes.contains { $0.sublabel?.isEmpty == false }
        let mightWrap = nodes.contains { $0.label.count > 16 }
        let boxWidth: CGFloat = orientation == .horizontal
            ? min(164, max(110, CGFloat(maxChars) * 6.5 + 24))
            : min(190, max(136, CGFloat(maxChars) * 6.5 + 24))
        let boxHeight: CGFloat = orientation == .horizontal
            ? (hasSublabels ? (mightWrap ? 64 : 56) : 50)
            : (hasSublabels ? (mightWrap ? 60 : 52) : 48)
        let boxSize = CGSize(width: boxWidth, height: boxHeight)
        let layerGap: CGFloat = orientation == .horizontal ? 42 : 44
        let rowGap: CGFloat = orientation == .horizontal ? 18 : 22

        let totalCrossSpan = CGFloat(maxRows) * (orientation == .horizontal ? boxSize.height : boxSize.width)
            + CGFloat(max(0, maxRows - 1)) * rowGap

        var placedNodes: [PlacedNode] = []
        var frameByID: [String: CGRect] = [:]
        var layerByID: [String: Int] = [:]

        for l in 0..<layerCount {
            let count = byLayer[l].count
            let crossSize = orientation == .horizontal ? boxSize.height : boxSize.width
            let layerCrossSpan = CGFloat(count) * crossSize + CGFloat(max(0, count - 1)) * rowGap
            let crossOffset = (totalCrossSpan - layerCrossSpan) / 2

            for (r, node) in byLayer[l].enumerated() {
                let x: CGFloat
                let y: CGFloat
                if orientation == .horizontal {
                    x = padding + CGFloat(l) * (boxSize.width + layerGap)
                    y = padding + crossOffset + CGFloat(r) * (boxSize.height + rowGap)
                } else {
                    x = padding + crossOffset + CGFloat(r) * (boxSize.width + rowGap)
                    y = padding + CGFloat(l) * (boxSize.height + layerGap)
                }
                let frame = CGRect(origin: CGPoint(x: x, y: y), size: boxSize)
                placedNodes.append(PlacedNode(node: node, frame: frame, layer: l, row: r))
                frameByID[node.id] = frame
                layerByID[node.id] = l
            }
        }

        var width: CGFloat
        var height: CGFloat
        if orientation == .horizontal {
            width = padding * 2 + CGFloat(layerCount) * boxSize.width + CGFloat(max(0, layerCount - 1)) * layerGap
            height = padding * 2 + totalCrossSpan
        } else {
            width = padding * 2 + totalCrossSpan
            height = padding * 2 + CGFloat(layerCount) * boxSize.height + CGFloat(max(0, layerCount - 1)) * layerGap
        }

        var placedEdges: [PlacedEdge] = []
        for edge in edges {
            guard let fromFrame = frameByID[edge.from], let toFrame = frameByID[edge.to],
                  let fromLayer = layerByID[edge.from], let toLayer = layerByID[edge.to] else { continue }

            let layerDelta = toLayer - fromLayer
            let start: CGPoint
            let end: CGPoint
            let control1: CGPoint
            let control2: CGPoint
            let isCurved: Bool
            let labelPoint: CGPoint

            if edge.from == edge.to {
                // Self-loop above the box
                start = CGPoint(x: fromFrame.midX - 14, y: fromFrame.minY)
                end = CGPoint(x: fromFrame.midX + 14, y: fromFrame.minY)
                control1 = CGPoint(x: fromFrame.midX - 24, y: fromFrame.minY - 34)
                control2 = CGPoint(x: fromFrame.midX + 24, y: fromFrame.minY - 34)
                isCurved = true
                labelPoint = CGPoint(x: fromFrame.midX, y: fromFrame.minY - 26)
            } else if orientation == .horizontal {
                if layerDelta > 0 {
                    start = CGPoint(x: fromFrame.maxX, y: fromFrame.midY)
                    end = CGPoint(x: toFrame.minX, y: toFrame.midY)
                    let skip = layerDelta > 1
                    isCurved = skip || abs(start.y - end.y) > 4
                    let dx = max(24, (end.x - start.x) * 0.45)
                    let arch: CGFloat = skip ? -28 : 0
                    control1 = CGPoint(x: start.x + dx, y: start.y + arch)
                    control2 = CGPoint(x: end.x - dx, y: end.y + arch)
                    labelPoint = skip
                        ? CGPoint(x: (start.x + end.x) / 2, y: min(start.y, end.y) - 18)
                        : CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 9)
                } else if layerDelta == 0 {
                    let down = toFrame.midY >= fromFrame.midY
                    start = CGPoint(x: fromFrame.midX, y: down ? fromFrame.maxY : fromFrame.minY)
                    end = CGPoint(x: toFrame.midX, y: down ? toFrame.minY : toFrame.maxY)
                    isCurved = false
                    control1 = start
                    control2 = end
                    labelPoint = CGPoint(x: (start.x + end.x) / 2 + 24, y: (start.y + end.y) / 2)
                } else {
                    // Back-edge curved below the nodes
                    start = CGPoint(x: fromFrame.midX, y: fromFrame.maxY)
                    end = CGPoint(x: toFrame.midX, y: toFrame.maxY)
                    let archY = max(fromFrame.maxY, toFrame.maxY) + 34
                    control1 = CGPoint(x: start.x, y: archY)
                    control2 = CGPoint(x: end.x, y: archY)
                    isCurved = true
                    labelPoint = CGPoint(x: (start.x + end.x) / 2, y: archY - 8)
                }
            } else {
                if layerDelta > 0 {
                    start = CGPoint(x: fromFrame.midX, y: fromFrame.maxY)
                    end = CGPoint(x: toFrame.midX, y: toFrame.minY)
                    let skip = layerDelta > 1
                    isCurved = skip || abs(start.x - end.x) > 4
                    let dy = max(22, (end.y - start.y) * 0.45)
                    let arch: CGFloat = skip ? 32 : 0
                    control1 = CGPoint(x: start.x + arch, y: start.y + dy)
                    control2 = CGPoint(x: end.x + arch, y: end.y - dy)
                    labelPoint = skip
                        ? CGPoint(x: max(start.x, end.x) + 24, y: (start.y + end.y) / 2)
                        : CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                } else if layerDelta == 0 {
                    let right = toFrame.midX >= fromFrame.midX
                    start = CGPoint(x: right ? fromFrame.maxX : fromFrame.minX, y: fromFrame.midY)
                    end = CGPoint(x: right ? toFrame.minX : toFrame.maxX, y: toFrame.midY)
                    isCurved = false
                    control1 = start
                    control2 = end
                    labelPoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 10)
                } else {
                    start = CGPoint(x: fromFrame.maxX, y: fromFrame.midY)
                    end = CGPoint(x: toFrame.maxX, y: toFrame.midY)
                    let archX = max(fromFrame.maxX, toFrame.maxX) + 36
                    control1 = CGPoint(x: archX, y: start.y)
                    control2 = CGPoint(x: archX, y: end.y)
                    isCurved = true
                    labelPoint = CGPoint(x: archX - 6, y: (start.y + end.y) / 2)
                }
            }

            placedEdges.append(PlacedEdge(
                edge: edge,
                start: start,
                end: end,
                control1: control1,
                control2: control2,
                labelPoint: labelPoint,
                isCurved: isCurved
            ))
        }

        // Expand and shift canvas bounds if self-loops, skip-edges, or back-edges extend outside node bounds.
        var minX = placedNodes.map(\.frame.minX).min() ?? padding
        var minY = placedNodes.map(\.frame.minY).min() ?? padding
        var maxX = placedNodes.map(\.frame.maxX).max() ?? width
        var maxY = placedNodes.map(\.frame.maxY).max() ?? height
        for pe in placedEdges {
            let pts = [pe.start, pe.end, pe.control1, pe.control2, pe.labelPoint]
            for pt in pts {
                minX = min(minX, pt.x - 12)
                minY = min(minY, pt.y - 12)
                maxX = max(maxX, pt.x + 12)
                maxY = max(maxY, pt.y + 12)
            }
        }
        let shiftX = max(0, padding - minX)
        let shiftY = max(0, padding - minY)
        if shiftX > 0 || shiftY > 0 {
            placedNodes = placedNodes.map {
                var n = $0
                n.frame = n.frame.offsetBy(dx: shiftX, dy: shiftY)
                return n
            }
            placedEdges = placedEdges.map {
                var e = $0
                e.start = CGPoint(x: e.start.x + shiftX, y: e.start.y + shiftY)
                e.end = CGPoint(x: e.end.x + shiftX, y: e.end.y + shiftY)
                e.control1 = CGPoint(x: e.control1.x + shiftX, y: e.control1.y + shiftY)
                e.control2 = CGPoint(x: e.control2.x + shiftX, y: e.control2.y + shiftY)
                e.labelPoint = CGPoint(x: e.labelPoint.x + shiftX, y: e.labelPoint.y + shiftY)
                return e
            }
            maxX += shiftX
            maxY += shiftY
        }
        width = max(width, maxX + padding)
        height = max(height, maxY + padding)

        return Layout(
            orientation: orientation,
            size: CGSize(width: max(220, width), height: max(100, height)),
            nodes: placedNodes,
            edges: placedEdges
        )
    }

    private enum VisitState { case unvisited, visiting, done }

    private func assignLayers() -> [String: Int] {
        var indegree: [String: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        for e in edges where e.from != e.to {
            indegree[e.to, default: 0] += 1
        }

        // Identify back-edges via DFS so cycles cannot cause infinite layer relaxation.
        var state: [String: VisitState] = [:]
        var backEdges: Set<Int> = []

        func dfs(_ u: String) {
            state[u] = .visiting
            for e in edges where e.from == u && e.from != e.to {
                switch state[e.to] ?? .unvisited {
                case .visiting: backEdges.insert(e.id)
                case .unvisited: dfs(e.to)
                case .done: break
                }
            }
            state[u] = .done
        }

        // Start DFS from roots first, then any disconnected/pure-cycle nodes in declaration order.
        for n in nodes where (indegree[n.id] ?? 0) == 0 && (state[n.id] ?? .unvisited) == .unvisited { dfs(n.id) }
        for n in nodes where (state[n.id] ?? .unvisited) == .unvisited { dfs(n.id) }

        var layer: [String: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        let dagEdges = edges.filter { $0.from != $0.to && !backEdges.contains($0.id) }
        for _ in 0..<nodes.count {
            var changed = false
            for e in dagEdges {
                let next = (layer[e.from] ?? 0) + 1
                if next > (layer[e.to] ?? 0) {
                    layer[e.to] = next
                    changed = true
                }
            }
            if !changed { break }
        }
        return layer
    }

    private func barycenter(_ neighbors: [String], rowIndex: [String: Double], fallback: Double) -> Double {
        guard !neighbors.isEmpty else { return fallback }
        let values = neighbors.compactMap { rowIndex[$0] }
        guard !values.isEmpty else { return fallback }
        return values.reduce(0, +) / Double(values.count)
    }

    // MARK: ASCII export

    func ascii() -> String {
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        func formatted(_ node: Node) -> String {
            let sub = node.sublabel.map { " (\($0))" } ?? ""
            return "\(node.shape.asciiGlyph) \(node.label)\(sub)"
        }

        let leftCol = edges.compactMap { byID[$0.from] }.map { formatted($0).count }.max() ?? 10
        let lines = edges.compactMap { edge -> String? in
            guard let from = byID[edge.from], let to = byID[edge.to] else { return nil }
            let left = formatted(from)
            let paddedLeft = left + String(repeating: " ", count: max(0, leftCol - left.count))
            let arrow: String = switch edge.style {
            case .solid: "──▶"
            case .dashed: "╌╌▶"
            case .bidirectional: "◀──▶"
            }
            let right = formatted(to)
            let label = edge.label.map { "  [\($0)]" } ?? ""
            return "\(paddedLeft)  \(arrow)  \(right)\(label)"
        }
        return lines.joined(separator: "\n")
    }
}
