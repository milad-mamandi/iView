import Testing
import Foundation
@testable import iView

/// A tracer in a throwaway folder (tests must never touch the real data folder).
func tempTracer(_ id: UUID = UUID(), start: Date = Date()) -> Tracer {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iview-trace-\(id.uuidString)")
    return Tracer(sessionID: id, start: start, directory: dir)
}

struct TraceTests {
    func events(_ t: Tracer) throws -> [TraceEvent] {
        t.flush()
        return Tracer.parse(try Data(contentsOf: t.dir.appendingPathComponent("trace.jsonl")))
    }

    @Test func writesAndReadsEventsInOrder() throws {
        let t = tempTracer(start: Date().addingTimeInterval(-2))
        let answer = UUID()
        t.log(TraceType.sessionStart, ["version": "1.0", "settings": .object(["autoAnswer": true])])
        t.log(TraceType.answerStart, answerID: answer, ["question": "Why us?", "chars": 12])
        let read = try events(t)
        #expect(read.map(\.type) == [TraceType.sessionStart, TraceType.answerStart])
        #expect(read[1].answerID == answer)
        #expect(read[1]["question"]?.string == "Why us?")
        #expect(read[1]["chars"]?.int == 12)
        #expect(read[0]["settings"]?.object?["autoAnswer"]?.bool == true)
        #expect(read[0].ms >= 2000)
    }

    @Test func blobsAreDeduplicated() throws {
        let t = tempTracer()
        let a = t.blob("a long system prompt")
        let b = t.blob("a long system prompt")
        let c = t.blob("another")
        t.flush()
        #expect(a == b && a != c)
        let files = try FileManager.default.contentsOfDirectory(atPath: t.dir.appendingPathComponent("blobs").path)
        #expect(files.count == 2)
        let text = try String(contentsOf: t.dir.appendingPathComponent("blobs/\(a).txt"), encoding: .utf8)
        #expect(text == "a long system prompt")
    }

    @Test func survivesATruncatedLastLine() throws {
        let t = tempTracer()
        t.log("one")
        t.log("two")
        t.close()
        let url = t.dir.appendingPathComponent("trace.jsonl")
        var data = try Data(contentsOf: url)
        data.append(Data(#"{"t":"2026-12-01T10:00:00.000Z","ms":5,"ty"#.utf8)) // crash mid-write
        try data.write(to: url)
        #expect(Tracer.parse(try Data(contentsOf: url)).map(\.type) == ["one", "two"])
        // Reopening continues the same journal.
        let again = tempTracer(t.sessionID, start: t.start)
        again.log("three")
        let read = try events(again)
        #expect(read.map(\.type).last == "three")
    }

    @Test func traceValueConvertsJSON() {
        let v = TraceValue(any: ["a": 1, "b": true, "c": ["x", NSNull()], "d": 2.5] as [String: Any])
        let o = v.object!
        #expect(o["a"] == .number(1))
        #expect(o["b"] == .bool(true))
        #expect(o["c"] == .array([.string("x"), .null]))
        #expect(o["d"]?.double == 2.5)
        struct S: Encodable { var name = "n"; var n = 3 }
        #expect(TraceValue.encoding(S()).object?["n"]?.int == 3)
    }

    @Test func hashIsStable() {
        #expect(Tracer.hash("abc") == Tracer.hash("abc"))
        #expect(Tracer.hash("abc").count == 24)
    }

    @Test func concurrentTracersAppendWithoutOverwritingAndFormatTimestampsSafely() async throws {
        let id = UUID()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("iview-trace-\(id.uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = Tracer(sessionID: id, start: Date(), directory: dir)
        let b = Tracer(sessionID: id, start: Date(), directory: dir)

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<25 {
                group.addTask {
                    let s = Tracer.formatTimestamp(Date())
                    #expect(Tracer.parseTimestamp(s) != nil)
                    a.log("a.\(i)", ["n": .n(i)])
                    b.log("b.\(i)", ["n": .n(i)])
                }
            }
        }
        a.close()
        b.close()
        let read = Tracer.parse(try Data(contentsOf: dir.appendingPathComponent("trace.jsonl")))
        #expect(read.count == 50)
    }
}
