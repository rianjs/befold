@testable import BefoldKit
import BefoldTestSupport
import Testing

/// 小さな予算を注入し、巨大な配列を実際に確保せず作業列の集計と拒否境界を検証する。
@Suite(testTimeLimit())
struct CsvQueryWorkingBudgetTests {
    private func document(_ source: String) throws -> CsvDocument {
        try CsvDocument(normalizedBytes: Array(source.utf8), delimiter: .comma)
    }

    private var twoColumns: CsvQuery {
        CsvQuery(headerMode: .firstRow, filters: [.contains(column: 0, value: ""), .isEmpty(column: 1)])
    }

    @Test("個々の列が入っても同時に使う列の合計予算を超えたら部分結果を返さない", arguments: [0, 320, 4096])
    func aggregateBudgetIncludesUncachedAndEvictedColumns(_ cacheLimit: Int) async throws {
        let source = try document("a,b,c\nx\nz\n")
        let engine = CsvQueryEngine(document: source, cacheByteLimit: cacheLimit, workingByteLimit: 700)
        let query = CsvQuery(headerMode: .firstRow, filters: [
            .contains(column: 0, value: ""), .isEmpty(column: 1), .isEmpty(column: 2),
        ])
        await #expect(throws: CsvQueryError.resourceLimit) { try await engine.execute(query) }

        // 失敗後も未表示の行を除外せず、予算内のクエリでは全件を返す。
        let complete = try await engine.execute(CsvQuery(headerMode: .firstRow))
        #expect(complete.totalDataRows == 2)
        #expect(complete.rowIDs == [1, 2])
    }

    @Test("個別要求で温まったキャッシュも同じ作業列予算へ数える")
    func cacheHitsCannotBypassAggregateBudget() async throws {
        let source = try document("a,b,c\nx\nz\n")
        let engine = CsvQueryEngine(document: source, cacheByteLimit: 4096, workingByteLimit: 512)
        _ = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [.contains(column: 0, value: "")]))
        _ = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [.isEmpty(column: 1)]))
        #expect(await engine.cachedByteCount > 512)
        await #expect(throws: CsvQueryError.resourceLimit) { try await engine.execute(twoColumns) }
    }

    @Test("同じ列の複数述語とソートは一度だけ予算へ数え、全結果を保つ")
    func repeatedReferencesChargeOneColumn() async throws {
        let source = try document("a,b,c\nz\nx\n")
        let engine = CsvQueryEngine(document: source, cacheByteLimit: 0, workingByteLimit: 512)
        let query = CsvQuery(
            headerMode: .firstRow,
            filters: [.contains(column: 0, value: ""), .oneOf(column: 0, values: ["x", "z"])],
            sort: CsvSort(column: 0)
        )
        let result = try await engine.execute(query)
        #expect(result.totalDataRows == 2)
        #expect(result.totalMatches == 2)
        #expect(result.rowIDs == [2, 1])
        #expect(try result.page(offset: 0, limit: 10).rows.map(\.cells) == [["x", "", ""], ["z", "", ""]])
        #expect(await engine.cachedByteCount == 0)
    }

    @Test("元の列値が収まっても正確な数値キーの追加分が予算を超えたら拒否する")
    func numericKeysConsumeAdditionalWorkingBudget() async throws {
        let source = try document("amount\n1\n2\n")
        let storage = try source.column(at: 0, maximumEstimatedBytes: 350)
        #expect(storage.values == ["amount", "1", "2"])
        #expect(storage.estimatedByteCount <= 350)
        #expect(throws: CsvQueryError.resourceLimit) {
            try CsvPreparedColumn(storage: storage, firstDataRow: 1, maximumEstimatedBytes: 350)
        }
        let engine = CsvQueryEngine(document: source, cacheByteLimit: 0, workingByteLimit: 350)
        await #expect(throws: CsvQueryError.resourceLimit) {
            try await engine.execute(CsvQuery(headerMode: .firstRow, sort: CsvSort(column: 0)))
        }
    }

    @Test("列配列の基礎格納量と追加セルの文字列量の両方に上限を適用する")
    func columnMaterializationHonorsItsBudget() throws {
        let small = try document("head\nx\n")
        #expect(throws: CsvQueryError.resourceLimit) {
            try small.column(at: 0, maximumEstimatedBytes: 0)
        }
        let complete = try small.column(at: 0, maximumEstimatedBytes: 256)
        #expect(complete.values == ["head", "x"])
        #expect(complete.estimatedByteCount <= 256)

        let larger = try document("head\n" + String(repeating: "x", count: 128))
        #expect(throws: CsvQueryError.resourceLimit) {
            try larger.column(at: 0, maximumEstimatedBytes: 256)
        }
    }

    @Test("予算加算は Int.max 付近でもオーバーフローせず、拒否で使用量を変えない")
    func budgetArithmeticRejectsOverflowWithoutMutation() throws {
        var budget = CsvColumnValues.Budget(limit: Int.max)
        try budget.add(Int.max - 1)
        #expect(throws: CsvQueryError.resourceLimit) { try budget.add(2) }
        #expect(budget.used == Int.max - 1)
        try budget.add(1)
        #expect(budget.used == Int.max)
        #expect(throws: CsvQueryError.resourceLimit) { try budget.add(1) }
        #expect(throws: CsvQueryError.resourceLimit) { try budget.add(-1) }
        #expect(budget.used == Int.max)
    }
}
