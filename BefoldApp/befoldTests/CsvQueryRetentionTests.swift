@testable import BefoldKit
import BefoldTestSupport
import Testing

/// 次の要求の成否と、最後に成功した結果のページ化権限を独立して検証する。
@Suite(testTimeLimit())
struct CsvQueryRetentionTests {
    private func document(_ text: String = "name\na\nb\n") throws -> CsvDocument {
        try CsvDocument(normalizedBytes: Array(text.utf8), delimiter: .comma)
    }

    private var replacementQuery: CsvQuery {
        CsvQuery(headerMode: .firstRow, filters: [.equals(column: 0, value: "a")])
    }

    private func waitForPublication(_ reached: AsyncGate, release: AsyncGate) async throws {
        await withTaskCancellationHandler {
            await reached.wait()
        } onCancel: {
            reached.open()
            release.open()
        }
        try Task.checkCancellation()
    }

    @Test("置換要求の公開直前まで旧結果をページ化し、成功時にだけ置き換える")
    func keepsAppliedResultUntilReplacementSucceeds() async throws {
        let reached = AsyncGate()
        let release = AsyncGate()
        let session = try CsvQuerySession(document: document(), beforePublish: { result in
            guard result.totalMatches == 1 else { return }
            reached.open()
            await release.wait()
        })
        let original = try await session.query(CsvQuery(headerMode: .firstRow))
        let replacement = Task { try await session.query(replacementQuery) }
        defer {
            release.open()
            replacement.cancel()
        }
        try await waitForPublication(reached, release: release)
        let during = try await session.page(original, offset: 0, limit: 10)
        #expect(during.queryID == original.queryID)
        #expect(during.rows.map(\.cells) == [["a"], ["b"]])

        release.open()
        let current = try await replacement.value
        await #expect(throws: CsvQueryError.staleResult) { try await session.page(original, offset: 0, limit: 10) }
        let after = try await session.page(current, offset: 0, limit: 10)
        #expect(after.queryID == current.queryID)
        #expect(after.rows.map(\.cells) == [["a"]])
    }

    @Test("入力不正と資源上限のどちらで失敗しても最後の成功結果をページ化できる")
    func failuresPreserveAppliedResult() async throws {
        let session = try CsvQuerySession(document: document())
        let original = try await session.query(CsvQuery(headerMode: .firstRow))
        await #expect(throws: CsvQueryError.invalidColumn) {
            try await session.query(CsvQuery(headerMode: .firstRow, sort: CsvSort(column: 1)))
        }
        let afterInvalid = try await session.page(original, offset: 0, limit: 10)
        #expect(afterInvalid.rows.map(\.cells) == [["a"], ["b"]])

        let oversized = String(repeating: "x", count: CsvQueryLimits.maxFieldBytes + 1)
        await #expect(throws: CsvQueryError.resourceLimit(.queryLiteralBytes)) {
            try await session.query(CsvQuery(headerMode: .firstRow, filters: [.contains(column: 0, value: oversized)]))
        }
        let afterLimit = try await session.page(original, offset: 0, limit: 10)
        #expect(afterLimit.queryID == original.queryID)
        #expect(afterLimit.rows.map(\.cells) == [["a"], ["b"]])

        let recovered = try await session.query(replacementQuery)
        #expect(recovered.totalMatches == 1)
        await #expect(throws: CsvQueryError.staleResult) { try await session.page(original, offset: 0, limit: 10) }
    }

    @Test("呼び出し元と公開 cancel のどちらも処理中の要求だけを取り消す", arguments: [false, true])
    func cancellationPreservesAppliedResult(_ usePublicCancel: Bool) async throws {
        let reached = AsyncGate()
        let release = AsyncGate()
        let session = try CsvQuerySession(document: document(), beforePublish: { result in
            guard result.totalMatches == 1 else { return }
            reached.open()
            await release.wait()
        })
        let original = try await session.query(CsvQuery(headerMode: .firstRow))
        let replacement = Task { try await session.query(replacementQuery) }
        defer {
            release.open()
            replacement.cancel()
        }
        try await waitForPublication(reached, release: release)
        if usePublicCancel {
            await session.cancel()
        } else {
            replacement.cancel()
        }
        let during = try await session.page(original, offset: 0, limit: 10)
        #expect(during.rows.map(\.cells) == [["a"], ["b"]])
        release.open()
        await #expect(throws: CancellationError.self) { try await replacement.value }
        let after = try await session.page(original, offset: 0, limit: 10)
        #expect(after.queryID == original.queryID)
        #expect(after.rows.map(\.cells) == [["a"], ["b"]])
    }

    @Test("同じ文書値への置換でも即座に旧結果と公開待ち要求を無効化する", arguments: [false, true])
    func documentReplacementAlwaysInvalidatesAppliedResult(_ sameDocument: Bool) async throws {
        let originalDocument = try document()
        let replacementDocument = sameDocument ? originalDocument : try document("name\nc\nd\n")
        let reached = AsyncGate()
        let release = AsyncGate()
        let session = CsvQuerySession(document: originalDocument, beforePublish: { result in
            guard result.totalMatches == 1 else { return }
            reached.open()
            await release.wait()
        })
        let original = try await session.query(CsvQuery(headerMode: .firstRow))
        let pending = Task { try await session.query(replacementQuery) }
        defer {
            release.open()
            pending.cancel()
        }
        try await waitForPublication(reached, release: release)
        await session.replaceDocument(replacementDocument)
        await #expect(throws: CsvQueryError.staleResult) { try await session.page(original, offset: 0, limit: 10) }
        release.open()
        await #expect(throws: CancellationError.self) { try await pending.value }
        await #expect(throws: CsvQueryError.invalidColumn) {
            try await session.query(CsvQuery(headerMode: .firstRow, sort: CsvSort(column: 1)))
        }
        await #expect(throws: CsvQueryError.staleResult) { try await session.page(original, offset: 0, limit: 10) }

        let current = try await session.query(CsvQuery(headerMode: .firstRow))
        let page = try await session.page(current, offset: 0, limit: 10)
        #expect(page.documentID == replacementDocument.documentID)
        #expect(page.rows.map(\.cells) == (sameDocument ? [["a"], ["b"]] : [["c"], ["d"]]))
    }
}
