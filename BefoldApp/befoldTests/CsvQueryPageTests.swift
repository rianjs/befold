@testable import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

@Suite(testTimeLimit())
struct CsvQueryPageTests {
    private func result(_ source: String) async throws -> CsvQueryResult {
        let document = try CsvDocument(normalizedBytes: Array(source.utf8), delimiter: .comma)
        return try await CsvQueryEngine(document: document).execute(CsvQuery(headerMode: .none))
    }

    @Test("幅広の表は行上限に加えてセル上限でもページを区切る")
    func widePagesRespectCellBudget() async throws {
        let width = 2000
        let row = Array(repeating: "x", count: width).joined(separator: ",") + "\n"
        let queryResult = try await result(String(repeating: row, count: 100))
        let first = try queryResult.page(offset: 0, limit: 1000)
        let expectedRows = CsvQueryLimits.maxPageCells / width
        #expect(first.rows.count == expectedRows)
        #expect(first.nextOffset == expectedRows)
        #expect(first.rows.flatMap(\.cells).count <= CsvQueryLimits.maxPageCells)
        let second = try queryResult.page(offset: expectedRows, limit: 1000)
        #expect(second.rows.count == 100 - expectedRows)
        #expect(second.rows.first?.sourceRecord == expectedRows)
        #expect(second.nextOffset == nil)
        #expect(second.totalMatches == 100)
    }

    @Test("UTF-8 バイト上限はレコード境界で止め、続きの位置は実際の行数を指す")
    func byteBudgetKeepsWholeRowsAndNextOffset() async throws {
        let value = String(repeating: "あ", count: CsvQueryLimits.maxPageUTF8Bytes / 18)
        let row = Array(repeating: value, count: 3).joined(separator: ",") + "\n"
        let queryResult = try await result(String(repeating: row, count: 3))
        let first = try queryResult.page(offset: 0, limit: 100)
        #expect(first.rows.count == 2)
        #expect(first.nextOffset == 2)
        #expect(first.rows.allSatisfy { $0.cells == [value, value, value] })
        let second = try queryResult.page(offset: 2, limit: 100)
        #expect(second.rows.count == 1)
        #expect(second.rows[0].sourceRecord == 2)
        #expect(second.nextOffset == nil)
    }

    @Test("一行だけでページ予算を超えた場合はセルを切らずに明示エラーを返す")
    func oversizedSingleRowFailsExplicitly() async throws {
        let value = String(repeating: "x", count: CsvQueryLimits.maxFieldBytes)
        let queryResult = try await result(Array(repeating: value, count: 5).joined(separator: ","))
        #expect(throws: CsvQueryError.resourceLimit(.pageRowBytes)) { try queryResult.page(offset: 0, limit: 1) }
        #expect(queryResult.totalMatches == 1)
    }

    @Test("巨大な見出しもページの文字列バイト予算に含める")
    func oversizedHeaderCannotBypassPageBudget() async throws {
        let label = String(repeating: "h", count: CsvQueryLimits.maxFieldBytes)
        let header = Array(repeating: label, count: 5).joined(separator: ",")
        let source = try CsvDocument(normalizedBytes: Array((header + "\nvalue\n").utf8), delimiter: .comma)
        let queryResult = try await CsvQueryEngine(document: source).execute(CsvQuery(headerMode: .firstRow))
        #expect(queryResult.totalMatches == 1)
        #expect(throws: CsvQueryError.resourceLimit(.pageMetadataBytes)) { try queryResult.page(offset: 0, limit: 1) }
        #expect(throws: CsvQueryError.resourceLimit(.pageMetadataBytes)) { try queryResult.page(offset: 1, limit: 1) }
    }
}
