import CoreGraphics
import Foundation

/// Lightweight whiteboard architecture diagram parsed from ```diagram fenced blocks
/// and rendered as native shapes (or aligned Unicode ASCII) in the overlay.
struct ArchDiagram: Equatable, Sendable {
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

    private static func findArrows(in line: String) -> [ArrowToken] {
        // Match `<->`, `-->`, `->`, `→` with optional Mermaid-style `|label|`, ignoring arrows inside brackets/parens.
        var result: [ArrowToken] = []
        var i = line.startIndex
        var parenDepth = 0
        var bracketDepth = 0
        var braceDepth = 0
        var angleDepth = 0

        while i < line.endIndex {
            let ch = line[i]
            // Check arrows only at top level (outside delimiters).
            if parenDepth == 0 && bracketDepth == 0 && braceDepth == 0 && angleDepth == 0 {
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
            switch ch {
            case "(": parenDepth += 1
            case ")": parenDepth = max(0, parenDepth - 1)
            case "[": bracketDepth += 1
            case "]": bracketDepth = max(0, bracketDepth - 1)
            case "{": braceDepth += 1
            case "}": braceDepth = max(0, braceDepth - 1)
            case "<": angleDepth += 1
            case ">": angleDepth = max(0, angleDepth - 1)
            default: break
            }
            i = line.index(after: i)
        }
        return result
    }

    private static func splitTrailingEdgeLabel(_ raw: String) -> (nodePart: String, label: String?)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var parenDepth = 0
        var bracketDepth = 0
        var braceDepth = 0
        var angleDepth = 0
        var sawDelimiter = false
        var lastClose: String.Index?

        for idx in s.indices {
            switch s[idx] {
            case "(": parenDepth += 1; sawDelimiter = true
            case ")": parenDepth = max(0, parenDepth - 1); if parenDepth == 0 { lastClose = idx }
            case "[": bracketDepth += 1; sawDelimiter = true
            case "]": bracketDepth = max(0, bracketDepth - 1); if bracketDepth == 0 { lastClose = idx }
            case "{": braceDepth += 1; sawDelimiter = true
            case "}": braceDepth = max(0, braceDepth - 1); if braceDepth == 0 { lastClose = idx }
            case "<": angleDepth += 1; sawDelimiter = true
            case ">": angleDepth = max(0, angleDepth - 1); if angleDepth == 0 { lastClose = idx }
            default: break
            }
        }

        let searchStart = (sawDelimiter ? lastClose.map { s.index(after: $0) } : nil) ?? s.startIndex
        if let colon = s[searchStart...].range(of: ":") {
            let left = String(s[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(s[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty {
                return (left, right.isEmpty ? nil : right)
            }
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

        let shape: Shape
        let inner: String
        let explicitShape: Bool

        if t.hasPrefix("[(") && t.hasSuffix(")]") && t.count >= 4 {
            shape = .database
            inner = String(t.dropFirst(2).dropLast(2))
            explicitShape = true
        } else if t.hasPrefix("((") && t.hasSuffix("))") && t.count >= 4 {
            shape = .cache
            inner = String(t.dropFirst(2).dropLast(2))
            explicitShape = true
        } else if t.hasPrefix("{{") && t.hasSuffix("}}") && t.count >= 4 {
            shape = .queue
            inner = String(t.dropFirst(2).dropLast(2))
            explicitShape = true
        } else if (t.hasPrefix("<") && t.hasSuffix(">")) || (t.hasPrefix("{") && t.hasSuffix("}")) {
            shape = .gateway
            inner = String(t.dropFirst().dropLast())
            explicitShape = true
        } else if t.hasPrefix("(") && t.hasSuffix(")") && t.count >= 2 {
            shape = .client
            inner = String(t.dropFirst().dropLast())
            explicitShape = true
        } else if t.hasPrefix("[") && t.hasSuffix("]") && t.count >= 2 {
            inner = String(t.dropFirst().dropLast())
            let inferred = inferShape(from: inner)
            shape = inferred ?? .service
            explicitShape = inferred != nil
        } else {
            inner = t
            let inferred = inferShape(from: inner)
            shape = inferred ?? .service
            explicitShape = inferred != nil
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

        for _ in 0..<3 {
            for l in 1..<layerCount {
                byLayer[l].sort { a, b in
                    let avgA = barycenter(incoming[a.id] ?? [], rowIndex: rowIndex, fallback: Double(originalRank[a.id] ?? 0))
                    let avgB = barycenter(incoming[b.id] ?? [], rowIndex: rowIndex, fallback: Double(originalRank[b.id] ?? 0))
                    if avgA != avgB { return avgA < avgB }
                    return (originalRank[a.id] ?? 0) < (originalRank[b.id] ?? 0)
                }
                for (r, n) in byLayer[l].enumerated() { rowIndex[n.id] = Double(r) }
            }
            if layerCount > 1 {
                for l in stride(from: layerCount - 2, through: 0, by: -1) {
                    byLayer[l].sort { a, b in
                        let avgA = barycenter(outgoing[a.id] ?? [], rowIndex: rowIndex, fallback: Double(originalRank[a.id] ?? 0))
                        let avgB = barycenter(outgoing[b.id] ?? [], rowIndex: rowIndex, fallback: Double(originalRank[b.id] ?? 0))
                        if avgA != avgB { return avgA < avgB }
                        return (originalRank[a.id] ?? 0) < (originalRank[b.id] ?? 0)
                    }
                    for (r, n) in byLayer[l].enumerated() { rowIndex[n.id] = Double(r) }
                }
            }
        }

        let maxRows = max(1, byLayer.map(\.count).max() ?? 1)
        let maxChars = nodes.map { max($0.label.count, $0.sublabel?.count ?? 0) }.max() ?? 10
        let padding: CGFloat = 18
        let hasSublabels = nodes.contains { $0.sublabel?.isEmpty == false }
        let boxWidth: CGFloat = orientation == .horizontal
            ? min(184, max(124, CGFloat(maxChars) * 7.0 + 28))
            : min(200, max(146, CGFloat(maxChars) * 7.0 + 28))
        let boxHeight: CGFloat = orientation == .horizontal ? (hasSublabels ? 58 : 54) : (hasSublabels ? 54 : 50)
        let boxSize = CGSize(width: boxWidth, height: boxHeight)
        let layerGap: CGFloat = orientation == .horizontal ? 58 : 48
        let rowGap: CGFloat = orientation == .horizontal ? 22 : 24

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

        let width: CGFloat
        let height: CGFloat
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

        return Layout(
            orientation: orientation,
            size: CGSize(width: max(220, width), height: max(100, height)),
            nodes: placedNodes,
            edges: placedEdges
        )
    }

    private func assignLayers() -> [String: Int] {
        var adj: [String: [String]] = [:]
        var indegree: [String: Int] = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        for e in edges where e.from != e.to {
            adj[e.from, default: []].append(e.to)
            indegree[e.to, default: 0] += 1
        }

        // Identify back-edges via DFS so cycles cannot cause infinite layer relaxation.
        var state: [String: Int] = [:] // 0 = unvisited, 1 = visiting, 2 = done
        var backEdges: Set<Int> = []

        func dfs(_ u: String) {
            state[u] = 1
            for e in edges where e.from == u && e.from != e.to {
                let s = state[e.to] ?? 0
                if s == 1 {
                    backEdges.insert(e.id)
                } else if s == 0 {
                    dfs(e.to)
                }
            }
            state[u] = 2
        }

        // Start DFS from roots first, then any disconnected/pure-cycle nodes in declaration order.
        for n in nodes where (indegree[n.id] ?? 0) == 0 && (state[n.id] ?? 0) == 0 { dfs(n.id) }
        for n in nodes where (state[n.id] ?? 0) == 0 { dfs(n.id) }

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
