@testable import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

@Suite(testTimeLimit())
struct CsvQueryLimitTests {
    private func engine() throws -> CsvQueryEngine {
        let document = try CsvDocument(normalizedBytes: Array("n\n1\n".utf8), delimiter: .comma)
        return CsvQueryEngine(document: document)
    }

    @Test("個々の巨大検索リテラルは列走査より先に明示エラーになる")
    func rejectsOversizedQueryLiterals() async throws {
        let queryEngine = try engine()
        let value = String(repeating: "9", count: CsvQueryLimits.maxFieldBytes + 1)
        let filters: [CsvFilter] = [
            .contains(column: 0, value: value), .equals(column: 0, value: value),
            .number(column: 0, comparison: .equal, value: value), .oneOf(column: 0, values: [value]),
        ]
        for filter in filters {
            await #expect(throws: CsvQueryError.resourceLimit(.queryLiteralBytes)) {
                try await queryEngine.execute(CsvQuery(headerMode: .firstRow, filters: [filter]))
            }
        }
    }

    @Test("oneOf の個別値が上限内でも、合計バイト上限を超えれば拒否する")
    func oneOfHasAnAggregateLiteralBudget() async throws {
        let queryEngine = try engine()
        let value = String(repeating: "x", count: CsvQueryLimits.maxFieldBytes)
        let values = Array(repeating: value, count: CsvQueryLimits.maxPageUTF8Bytes / value.utf8.count + 1)
        await #expect(throws: CsvQueryError.resourceLimit(.queryValuesBytes)) {
            try await queryEngine.execute(CsvQuery(headerMode: .firstRow, filters: [
                .oneOf(column: 0, values: values),
            ]))
        }
        let valid = try await queryEngine.execute(CsvQuery(headerMode: .firstRow, filters: [
            .contains(column: 0, value: value),
        ]))
        #expect(valid.totalDataRows == 1)
        #expect(valid.totalMatches == 0)
    }
}
