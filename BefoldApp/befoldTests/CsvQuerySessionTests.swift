@testable import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

/// セッションごとのクエリ状態と、ファイル置換・キャンセル境界を検証する。
@Suite(testTimeLimit())
struct CsvQuerySessionTests {
    @Test("同じ内容でも別文書の識別子とクエリ状態は混ざらない")
    func sessionsAreIndependent() async throws {
        let data = Data("name,value\na,2\nb,1\n".utf8)
        let firstDocument = try await CsvDocument.load(data: data)
        let secondDocument = try await CsvDocument.load(data: data)
        let first = CsvQuerySession(document: firstDocument)
        let second = CsvQuerySession(document: secondDocument)
        let result = try await first.query(CsvQuery(headerMode: .firstRow, filters: [.equals(column: 0, value: "a")]))
        let other = try await second.query(CsvQuery(headerMode: .firstRow))
        #expect(result.totalMatches == 1)
        #expect(other.totalMatches == 2)
        #expect(result.documentID != other.documentID)
        let repeated = try await first.query(CsvQuery(headerMode: .firstRow))
        #expect(repeated.totalMatches == 2)
        #expect(repeated.queryID != result.queryID)
    }

    @Test("文書置換で以前の型キャッシュと結果を引き継がない")
    func replacementResetsTypedColumns() async throws {
        let original = try await CsvDocument.load(data: Data("value\n2\n1\n".utf8))
        let replacement = try await CsvDocument.load(data: Data("value\nword\n".utf8))
        let session = CsvQuerySession(document: original)
        let numeric = CsvQuery(
            headerMode: .firstRow,
            filters: [.number(column: 0, comparison: .greaterThan, value: "0")]
        )
        let before = try await session.query(numeric)
        #expect(before.totalMatches == 2)
        await session.replaceDocument(replacement)
        await #expect(throws: CsvQueryError.nonNumericColumn) { try await session.query(numeric) }
        let after = try await session.query(CsvQuery(headerMode: .firstRow))
        #expect(after.documentID == replacement.documentID)
        #expect(try after.page(offset: 0, limit: 10).rows.map(\.cells) == [["word"]])
        // 以前受け取った結果も不変スナップショットなので、新文書の値に変化しない。
        #expect(try before.page(offset: 0, limit: 10).rows.map(\.cells) == [["2"], ["1"]])
    }

    @Test("呼び出し元のキャンセルを伝搬し、次のクエリは実行できる")
    func cancellationDoesNotPoisonSession() async throws {
        let document = try await CsvDocument.load(data: Data("a,1\nb,2\n".utf8))
        let session = CsvQuerySession(document: document)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await session.query(CsvQuery(headerMode: .none))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        await session.cancel()
        let result = try await session.query(CsvQuery(headerMode: .none))
        #expect(result.totalMatches == 2)
    }

    @Test("新しいクエリの成功後は古いページ要求を拒否し、cancel は成功済み結果を保つ")
    func rejectsSupersededPages() async throws {
        let document = try await CsvDocument.load(data: Data("name\na\nb\n".utf8))
        let session = CsvQuerySession(document: document)
        let original = try await session.query(CsvQuery(headerMode: .firstRow))
        let firstPage = try await session.page(original, offset: 0, limit: 10)
        #expect(firstPage.rows.count == 2)
        let current = try await session.query(CsvQuery(
            headerMode: .firstRow,
            filters: [.equals(column: 0, value: "b")]
        ))
        await #expect(throws: CsvQueryError.staleResult) { try await session.page(original, offset: 0, limit: 10) }
        let currentPage = try await session.page(current, offset: 0, limit: 10)
        #expect(currentPage.rows.map(\.cells) == [["b"]])
        await session.cancel()
        let retained = try await session.page(current, offset: 0, limit: 10)
        #expect(retained.queryID == current.queryID)
        #expect(retained.rows.map(\.cells) == [["b"]])
    }
}
