@testable import BefoldKit
import BefoldTestSupport
import Testing

/// 小さな予算を注入し、巨大な配列を実際に確保せず一列ずつの処理と拒否境界を検証する。
@Suite(testTimeLimit())
struct CsvQueryWorkingBudgetTests {
    private func document(_ source: String) throws -> CsvDocument {
        try CsvDocument(normalizedBytes: Array(source.utf8), delimiter: .comma)
    }

    private var manyColumns: CsvQuery {
        CsvQuery(
            headerMode: .firstRow,
            filters:
            [.contains(column: 0, value: "")] + (1 ..< 8).map { .isEmpty(column: $0) }
        )
    }

    @Test("列の合計が作業予算を超えても一列ずつ処理し、未保持・追出し・保持で結果が変わらない", arguments: [0, 320, 4096])
    func individuallyFittingColumnsCompleteSequentially(_ cacheLimit: Int) async throws {
        let source = try document("a,b,c,d,e,f,g,h\nx\nz\n")
        let engine = CsvQueryEngine(document: source, cacheByteLimit: cacheLimit, workingByteLimit: 512)
        let result = try await engine.execute(manyColumns)
        #expect(result.totalDataRows == 2)
        #expect(result.totalMatches == 2)
        #expect(result.rowIDs == [1, 2])
        // 追い出した列も、今回全件を調べた型情報は結果に残す。
        #expect(result.columns.map(\.type) == Array(repeating: .text, count: 8))
        #expect(try result.page(offset: 0, limit: 10).rows.map(\.cells) == [
            ["x", "", "", "", "", "", "", ""], ["z", "", "", "", "", "", "", ""],
        ])
        #expect(await engine.cachedByteCount <= cacheLimit)
    }

    @Test("温まった各列も作業予算を共有せず、保持予算の範囲で再利用する")
    func warmColumnsUseIndependentWorkingBudgets() async throws {
        let source = try document("a,b,c,d,e,f,g,h\nx\nz\n")
        let engine = CsvQueryEngine(document: source, cacheByteLimit: 4096, workingByteLimit: 512)
        for filter in manyColumns.filters {
            _ = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [filter]))
        }
        #expect(await engine.cachedByteCount > 512)
        let result = try await engine.execute(manyColumns)
        #expect(result.totalMatches == 2)
        #expect(result.rowIDs == [1, 2])
        #expect(await engine.cachedByteCount <= 4096)
    }

    @Test("同じ列の複数述語とソートを最後の一回にまとめ、列間の AND と順序を保つ")
    func repeatedReferencesAndFilteredSortShareOneColumnPass() async throws {
        // zz・qa・xa はそれぞれ別の述語だけで除外し、どの述語を失っても結果に現れる。
        let source = try document("a,b,c\nza,keep\nxa,drop\nya,keep\nzz,keep\nqa,keep\n")
        let engine = CsvQueryEngine(document: source, cacheByteLimit: 0, workingByteLimit: 1024)
        let query = CsvQuery(
            headerMode: .firstRow,
            filters: [
                .contains(column: 0, value: "a"), .equals(column: 1, value: "keep"),
                .oneOf(column: 0, values: ["za", "xa", "ya", "zz"]),
            ],
            sort: CsvSort(column: 0)
        )
        let result = try await engine.execute(query)
        #expect(result.totalDataRows == 5)
        #expect(result.totalMatches == 2)
        #expect(result.rowIDs == [3, 1])
        #expect(result.columns.map(\.type) == [.text, .text, .unknown])
        #expect(try result.page(offset: 0, limit: 10).rows.map(\.cells) == [["ya", "keep", ""], ["za", "keep", ""]])
        #expect(await engine.cachedByteCount == 0)
    }

    @Test("元の列値が収まっても正確な数値キーの追加分が予算を超えたら拒否する")
    func numericKeysConsumeAdditionalWorkingBudget() async throws {
        let source = try document("amount\n1\n2\n")
        let storage = try source.column(at: 0, maximumEstimatedBytes: 350)
        #expect(storage.values == ["amount", "1", "2"])
        #expect(storage.estimatedByteCount <= 350)
        #expect(throws: CsvQueryError.resourceLimit(.workingMemory)) {
            try CsvPreparedColumn(storage: storage, firstDataRow: 1, maximumEstimatedBytes: 350)
        }
        let engine = CsvQueryEngine(document: source, cacheByteLimit: 0, workingByteLimit: 350)
        await #expect(throws: CsvQueryError.resourceLimit(.workingMemory)) {
            try await engine.execute(CsvQuery(headerMode: .firstRow, sort: CsvSort(column: 0)))
        }
    }

    @Test("列配列の基礎格納量と追加セルの文字列量の両方に上限を適用する")
    func columnMaterializationHonorsItsBudget() throws {
        let small = try document("head\nx\n")
        #expect(throws: CsvQueryError.resourceLimit(.workingMemory)) {
            try small.column(at: 0, maximumEstimatedBytes: 0)
        }
        let complete = try small.column(at: 0, maximumEstimatedBytes: 256)
        #expect(complete.values == ["head", "x"])
        #expect(complete.estimatedByteCount <= 256)

        let larger = try document("head\n" + String(repeating: "x", count: 128))
        #expect(throws: CsvQueryError.resourceLimit(.workingMemory)) {
            try larger.column(at: 0, maximumEstimatedBytes: 256)
        }
    }

    @Test("予算加算は Int.max 付近でもオーバーフローせず、拒否で使用量を変えない")
    func budgetArithmeticRejectsOverflowWithoutMutation() throws {
        var budget = CsvColumnValues.Budget(limit: Int.max)
        try budget.add(Int.max - 1)
        #expect(throws: CsvQueryError.resourceLimit(.workingMemory)) { try budget.add(2) }
        #expect(budget.used == Int.max - 1)
        try budget.add(1)
        #expect(budget.used == Int.max)
        #expect(throws: CsvQueryError.resourceLimit(.workingMemory)) { try budget.add(1) }
        #expect(throws: CsvQueryError.resourceLimit(.workingMemory)) { try budget.add(-1) }
        #expect(budget.used == Int.max)
    }
}
