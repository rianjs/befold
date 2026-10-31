@testable import BefoldKit
import BefoldTestSupport
import Testing

/// worker が完了していて cancel だけでは防げない、結果公開直前の世代交代を再現する。
/// ゲートで進行を決め、実行時間や actor の偶然のスケジュールには依存しない。
@Suite(testTimeLimit())
struct CsvQuerySupersessionTests {
    private func document(_ text: String) throws -> CsvDocument {
        try CsvDocument(normalizedBytes: Array(text.utf8), delimiter: .comma)
    }

    /// 打ち切り時も continuation を解放し、待機中の旧タスクを残さない。
    private func waitForPublication(_ reached: AsyncGate, release: AsyncGate) async throws {
        await withTaskCancellationHandler {
            await reached.wait()
        } onCancel: {
            reached.open()
            release.open()
        }
        try Task.checkCancellation()
    }

    @Test("完成済みの旧クエリは新クエリの結果とページを上書きしない")
    func supersededCompletedQueryCannotPublish() async throws {
        let doc = try document("name,value\nold,1\nnew,2\n")
        let reached = AsyncGate()
        let release = AsyncGate()
        let session = CsvQuerySession(document: doc, beforePublish: { result in
            guard result.totalMatches == 1 else { return }
            reached.open()
            await release.wait()
        })
        let first = Task {
            try await session.query(CsvQuery(headerMode: .firstRow, filters: [.equals(column: 0, value: "old")]))
        }
        defer {
            release.open()
            first.cancel()
        }
        try await waitForPublication(reached, release: release)
        let current = try await session.query(CsvQuery(headerMode: .firstRow))
        release.open()
        await #expect(throws: CancellationError.self) { try await first.value }

        let page = try await session.page(current, offset: 0, limit: 10)
        #expect(page.queryID == current.queryID)
        #expect(page.documentID == doc.documentID)
        #expect(page.totalMatches == 2)
        #expect(page.rows.map(\.cells) == [["old", "1"], ["new", "2"]])
    }

    @Test("文書置換前に完成した旧結果を破棄し、新文書のページを維持する")
    func replacementDuringPublicationCannotRestoreOldDocument() async throws {
        let original = try document("name,value\nold,1\n")
        let replacement = try document("name,value\nreplacement,4\n")
        let reached = AsyncGate()
        let release = AsyncGate()
        let session = CsvQuerySession(document: original, beforePublish: { result in
            guard result.documentID == original.documentID else { return }
            reached.open()
            await release.wait()
        })
        let first = Task { try await session.query(CsvQuery(headerMode: .firstRow)) }
        defer {
            release.open()
            first.cancel()
        }
        try await waitForPublication(reached, release: release)
        await session.replaceDocument(replacement)
        let current = try await session.query(CsvQuery(headerMode: .firstRow))
        release.open()
        await #expect(throws: CancellationError.self) { try await first.value }

        let page = try await session.page(current, offset: 0, limit: 10)
        #expect(current.documentID == replacement.documentID)
        #expect(page.documentID == replacement.documentID)
        #expect(page.queryID == current.queryID)
        #expect(page.rows.map(\.cells) == [["replacement", "4"]])
    }
}
