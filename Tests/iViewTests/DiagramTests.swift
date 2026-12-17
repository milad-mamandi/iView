import Testing
import CoreGraphics
@testable import iView

@Suite struct DiagramTests {
    @Test func parsesAllSixShapesChainedArrowsAndLabels() throws {
        let raw = """
        # Comment ignored
        (Mobile Client) -> <API Gateway | TLS> -> [Auth Service] -> ((Redis Cache))
        [Auth Service] --> {{Kafka Events}} --> [(Postgres DB | Primary)] : async write
        [Auth Service] <->|verify| [Token Store]
        """
        let diagram = try #require(ArchDiagram.parse(raw))
        let byID = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.id, $0) })

        #expect(byID["mobile_client"]?.shape == .client)
        #expect(byID["api_gateway"]?.shape == .gateway)
        #expect(byID["api_gateway"]?.sublabel == "TLS")
        #expect(byID["auth_service"]?.shape == .service)
        #expect(byID["redis_cache"]?.shape == .cache)
        #expect(byID["kafka_events"]?.shape == .queue)
        #expect(byID["postgres_db"]?.shape == .database)
        #expect(byID["postgres_db"]?.sublabel == "Primary")

        #expect(diagram.edges.count == 6)
        #expect(diagram.edges[3].style == .dashed)
        #expect(diagram.edges[4].label == "async write")
        #expect(diagram.edges[5].style == .bidirectional)
        #expect(diagram.edges[5].label == "verify")
    }

    @Test func infersShapesFromKeywordsAndReusesDeclaredIDs() throws {
        let raw = """
        api:[Order API | Go] -> [PostgreSQL]
        api -> [Redis]
        api --> [SQS Queue]
        [Browser] -> [ALB] -> api
        """
        let diagram = try #require(ArchDiagram.parse(raw))
        let byID = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.id, $0) })
        #expect(byID["api"]?.label == "Order API")
        #expect(byID["api"]?.sublabel == "Go")
        #expect(byID["api"]?.shape == .service)
        #expect(byID["postgresql"]?.shape == .database)
        #expect(byID["redis"]?.shape == .cache)
        #expect(byID["sqs_queue"]?.shape == .queue)
        #expect(byID["browser"]?.shape == .client)
        #expect(byID["alb"]?.shape == .gateway)
    }

    @Test func returnsNilForPartialOrSingleNodeInput() {
        #expect(ArchDiagram.parse("") == nil)
        #expect(ArchDiagram.parse("[Only One]") == nil)
        #expect(ArchDiagram.parse("Client -> ") == nil)
    }

    @Test func layoutHandlesCyclesWithoutOverlappingBoxes() throws {
        let raw = """
        (Client) -> <LB> -> [Worker A] -> [(DB)]
        [Worker A] -> [Worker B] --> [Worker A]
        [Worker B] -> ((Cache))
        """
        let diagram = try #require(ArchDiagram.parse(raw))
        let layout = diagram.layout()
        #expect(layout.nodes.count == 6)
        #expect(layout.edges.count == 6)
        #expect(layout.size.width > 0 && layout.size.height > 0)

        for i in layout.nodes.indices {
            for j in (i + 1)..<layout.nodes.count {
                #expect(!layout.nodes[i].frame.intersects(layout.nodes[j].frame))
            }
        }

        let bounds = CGRect(origin: .zero, size: layout.size)
        for edge in layout.edges {
            for pt in [edge.start, edge.end, edge.control1, edge.control2, edge.labelPoint] {
                #expect(bounds.contains(pt), "Edge point \(pt) should lie inside \(bounds)")
            }
        }

        let wide = try #require(ArchDiagram.parse("(Client) -> [Notification Service | Async Fanout]")).layout()
        #expect(wide.nodes.allSatisfy { $0.frame.width > 110 && $0.frame.width <= 164 })

        let sublabelNotDB = try #require(ArchDiagram.parse("(Client) -> [Rate Limiter | Token Bucket] -> [(Postgres)]"))
        let subMap = Dictionary(uniqueKeysWithValues: sublabelNotDB.nodes.map { ($0.id, $0) })
        #expect(subMap["rate_limiter"]?.shape == .service)
        #expect(subMap["postgres"]?.shape == .database)

        let angleInLabel = try #require(ArchDiagram.parse("""
        <LB> -> [API | < 50ms] -> [Worker | > 10k QPS] -> [(DB)]
        Client < Edge -> ((Redis))
        """))
        #expect(angleInLabel.edges.count == 4)
        let angleMap = Dictionary(uniqueKeysWithValues: angleInLabel.nodes.map { ($0.id, $0) })
        #expect(angleMap["api"]?.sublabel == "< 50ms")
        #expect(angleMap["worker"]?.sublabel == "> 10k QPS")
    }

    @Test func layoutSwitchesToVerticalForDeepPipelinesAndProducesReadableASCII() throws {
        let raw = """
        (Client) -> <Edge> -> [Gateway] -> [Auth] -> [Router] -> [Worker] -> [(Store)]
        """
        let diagram = try #require(ArchDiagram.parse(raw))
        let layout = diagram.layout()
        #expect(layout.orientation == .vertical)

        let ascii = diagram.ascii()
        #expect(ascii.contains("◯ Client"))
        #expect(ascii.contains("◇ Edge"))
        #expect(ascii.contains("⛁ Store"))
        #expect(ascii.contains("──▶"))
    }

    @Test func preservesNodesWhenEdgeLabelsContainParentheses() throws {
        let raw = """
        (Client) -> [API]: REST (JSON)
        [API] -> [(DB)]: SQL (read)
        """
        let diagram = try #require(ArchDiagram.parse(raw))
        #expect(diagram.nodes.map(\.id) == ["client", "api", "db"])
        #expect(diagram.edges.count == 2)
        #expect(diagram.edges[0].label == "REST (JSON)")
        #expect(diagram.edges[1].label == "SQL (read)")
    }
}
