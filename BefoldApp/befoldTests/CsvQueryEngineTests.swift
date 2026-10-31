@testable import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

@Suite(testTimeLimit())
struct CsvQueryEngineTests {
    private func document(_ text: String) throws -> CsvDocument {
        try CsvDocument(normalizedBytes: Array(text.utf8), delimiter: .comma)
    }

    @Test("全ファイルを絞り込み、未表示の末尾レコードも結果に含める")
    func filtersBeyondInitialPreview() async throws {
        let source = "name,value\n" + (0 ..< 2500).map { "row\($0),\($0)\n" }.joined()
        let engine = try CsvQueryEngine(document: document(source))
        let result = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
            .number(column: 1, comparison: .greaterThanOrEqual, value: "2498"),
        ]))
        let page = try result.page(offset: 0, limit: 100)
        #expect(result.totalDataRows == 2500)
        #expect(result.totalMatches == 2)
        #expect(page.rows.map(\.sourceRecord) == [2499, 2500])
        #expect(page.rows.map { $0.cells[0] } == ["row2498", "row2499"])
        #expect(page.columns.map(\.name) == ["name", "value"])
    }

    @Test("全件をソートしてからページを切り、後続ページにも同じ見出しを返す")
    func sortsCompleteResultBeforePaging() async throws {
        let engine = try CsvQueryEngine(document: document("label,n\nA,2\nB,10\nC,1\nD,9\n"))
        let result = try await engine.execute(CsvQuery(
            headerMode: .firstRow, sort: CsvSort(column: 1, direction: .descending)
        ))
        let first = try result.page(offset: 0, limit: 2)
        let second = try result.page(offset: 2, limit: 2)
        #expect(first.rows.map(\.sourceRecord) == [2, 4])
        #expect(second.rows.map(\.sourceRecord) == [1, 3])
        #expect(first.nextOffset == 2)
        #expect(second.nextOffset == nil)
        #expect(first.columns == second.columns)
        #expect(first.queryID == second.queryID)
        #expect(first.documentID == result.documentID)
        #expect(first.totalMatches == 4)
    }

    @Test("ヘッダー無しでは先頭レコードも対象で、ヘッダー切替時に型キャッシュを分ける")
    func headerModeKeepsFirstRecordAndSeparatesInference() async throws {
        let engine = try CsvQueryEngine(document: document("amount\n2\n10\n"))
        let headed = try await engine.execute(CsvQuery(headerMode: .firstRow, sort: CsvSort(column: 0)))
        #expect(headed.columns[0].type == .decimal)
        let unheaded = try await engine.execute(CsvQuery(headerMode: .none, sort: CsvSort(column: 0)))
        #expect(unheaded.columns[0].type == .text)
        #expect(unheaded.columns[0].name == "1")
        #expect(unheaded.totalDataRows == 3)
        #expect(try unheaded.page(offset: 0, limit: 10).rows.map(\.sourceRecord) == [2, 1, 0])
    }

    @Test("空の見出しは列番号で補い、重複ラベルでも列番号で照合する")
    func blankAndDuplicateHeadersKeepColumnIdentity() async throws {
        let engine = try CsvQueryEngine(document: document(
            ",same,same\nfirst,wanted,other\nsecond,other,wanted\n"
        ))
        let result = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
            .equals(column: 1, value: "wanted"),
        ]))
        #expect(result.columns.map(\.name) == ["1", "same", "same"])
        #expect(result.columns.map(\.index) == [0, 1, 2])
        #expect(result.columns.map(\.type) == [.unknown, .text, .unknown])
        #expect(result.rowIDs == [1])
    }

    @Test("末尾の非数値を無視せず列全体を文字列と判定する")
    func lateTextPreventsNumericInference() async throws {
        let source = "value\n" + String(repeating: "1\n", count: 1200) + "1/3\n"
        let engine = try CsvQueryEngine(document: document(source))
        let result = try await engine.execute(CsvQuery(headerMode: .firstRow, sort: CsvSort(column: 0)))
        #expect(result.columns[0].type == .text)
        await #expect(throws: CsvQueryError.nonNumericColumn) {
            try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
                .number(column: 0, comparison: .greaterThan, value: "0"),
            ]))
        }
    }

    @Test("十進数は精度を落とさず比較し、降順でも同値の元順序を保つ")
    func exactDecimalsAndDescendingTies() async throws {
        let engine = try CsvQueryEngine(document: document(
            "value\n9007199254740992\n9007199254740993\n1\n1.0\n+1.00\n-0\n0\n"
        ))
        let result = try await engine.execute(CsvQuery(
            headerMode: .firstRow, sort: CsvSort(column: 0, direction: .descending)
        ))
        #expect(try result.page(offset: 0, limit: 100).rows.map(\.sourceRecord) == [2, 1, 3, 4, 5, 6, 7])
        let filtered = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
            .number(column: 0, comparison: .greaterThan, value: "9007199254740992"),
        ]))
        #expect(try filtered.page(offset: 0, limit: 100).rows.map(\.sourceRecord) == [2])
    }

    @Test("数値比較の全演算子は正確な同値と空値を同じ規則で扱う")
    func numericComparisonsShareExactEquality() async throws {
        let engine = try CsvQueryEngine(document: document("n,label\n-2,a\n0,b\n1.00,c\n1,d\n2.5,e\n,blank\n"))
        let cases: [(CsvNumberComparison, [Int])] = [
            (.lessThan, [1, 2]), (.lessThanOrEqual, [1, 2, 3, 4]), (.equal, [3, 4]),
            (.greaterThanOrEqual, [3, 4, 5]), (.greaterThan, [5]),
        ]
        for (comparison, expected) in cases {
            let result = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
                .number(column: 0, comparison: comparison, value: " 1 "),
            ]))
            #expect(result.rowIDs == expected)
        }
    }

    @Test("数値の空白は末尾に置くが、isEmpty は空文字・欠落フィールドだけに一致する")
    func blanksRemainLastWithoutChangingEmptySemantics() async throws {
        let engine = try CsvQueryEngine(document: document("name,n\na,2\nb,\nc,  \nd,1\ne\n"))
        for direction in [CsvSortDirection.ascending, .descending] {
            let sorted = try await engine.execute(CsvQuery(
                headerMode: .firstRow, sort: CsvSort(column: 1, direction: direction)
            ))
            let ids = try sorted.page(offset: 0, limit: 100).rows.map(\.sourceRecord)
            #expect(Array(ids.suffix(3)) == [2, 3, 5])
        }
        let empty = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [.isEmpty(column: 1)]))
        #expect(try empty.page(offset: 0, limit: 100).rows.map(\.sourceRecord) == [2, 5])
    }

    @Test("文字列の空値も方向によらず末尾に置き、大文字小文字と先頭ゼロを保つ")
    func textOrderingIsLiteralAndEmptyLast() async throws {
        let engine = try CsvQueryEngine(document: document("id,label\na,01\nb,1\nc,\nd,  \ne,A\nf,a\n"))
        let sorted = try await engine.execute(CsvQuery(
            headerMode: .firstRow, sort: CsvSort(column: 1, direction: .descending)
        ))
        #expect(sorted.columns[1].type == .text)
        #expect(try sorted.page(offset: 0, limit: 100).rows.last?.sourceRecord == 3)
        let exact = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
            .equals(column: 1, value: "1"),
        ]))
        #expect(try exact.page(offset: 0, limit: 100).rows.map(\.sourceRecord) == [2])
    }

    @Test("oneOf 内は OR、列間は AND で、検索入力のバックスラッシュは展開しない")
    func combinesLiteralPredicates() async throws {
        let engine = try CsvQueryEngine(document: document("name,kind\na\\nb,x\na\\nb,y\nalpha,z\n"))
        let result = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
            .oneOf(column: 1, values: ["missing", "z", "x"]), .contains(column: 0, value: "\n"),
        ]))
        #expect(try result.page(offset: 0, limit: 100).rows.map(\.sourceRecord) == [1])
        let literal = try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
            .contains(column: 0, value: "\\n"),
        ]))
        #expect(literal.totalMatches == 0)
    }

    @Test("空ファイルとゼロ一致は別の件数を保持し、ページ範囲外は安全な空ページを返す")
    func emptyAndOutOfRangePagesRetainMetadata() async throws {
        let engine = try CsvQueryEngine(document: document(""))
        let result = try await engine.execute(CsvQuery())
        #expect(result.totalDataRows == 0)
        #expect(result.totalMatches == 0)
        let page = try result.page(offset: Int.max, limit: 1)
        #expect(page.rows.isEmpty)
        #expect(page.offset == Int.max)
        #expect(page.nextOffset == nil)
        #expect(throws: CsvQueryError.invalidPage) { try result.page(offset: -1, limit: 1) }
        #expect(throws: CsvQueryError.invalidPage) { try result.page(offset: 0, limit: 0) }
        #expect(throws: CsvQueryError.invalidPage) { try result.page(offset: 0, limit: 1001) }
    }

    @Test("一致ゼロになる述語が先にあっても不正な列・数値を見逃さない")
    func validatesAllPredicatesBeforeFiltering() async throws {
        let engine = try CsvQueryEngine(document: document("name,n\na,2\n"))
        await #expect(throws: CsvQueryError.invalidColumn) {
            try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
                .equals(column: 0, value: "missing"), .isEmpty(column: -1),
            ]))
        }
        await #expect(throws: CsvQueryError.invalidNumber) {
            try await engine.execute(CsvQuery(headerMode: .firstRow, filters: [
                .equals(column: 0, value: "missing"),
                .number(column: 1, comparison: .equal, value: "nan"),
            ]))
        }
    }

    @Test("一致ゼロでも後続列の数値型を検証し、ソート列への延期でも見逃さない", arguments: [false, true])
    func validatesLaterNumericColumnAfterNoMatches(_ sortFilteredColumn: Bool) async throws {
        let engine = try CsvQueryEngine(document: document("name,n\na,2\nb,text\n"))
        let query = CsvQuery(
            headerMode: .firstRow,
            filters: [
                .equals(column: 0, value: "missing"),
                .number(column: 1, comparison: .equal, value: "2"),
            ],
            sort: sortFilteredColumn ? CsvSort(column: 1) : nil
        )
        await #expect(throws: CsvQueryError.nonNumericColumn) { try await engine.execute(query) }
    }

    @Test("前の列で絞り込んでも列型は除外行を含むファイル全体から判断する")
    func filteringDoesNotNarrowTypeInference() async throws {
        let engine = try CsvQueryEngine(document: document("name,n\nkeep,2\ndrop,text\n"))
        let query = CsvQuery(
            headerMode: .firstRow,
            filters: [.equals(column: 0, value: "keep")], sort: CsvSort(column: 1)
        )
        let result = try await engine.execute(query)
        #expect(result.rowIDs == [1])
        #expect(result.columns[1].type == .text)
    }

    @Test("列キャッシュを保持できない予算でも全ファイルの結果は同じ")
    func oversizedColumnsUseCompleteUncachedEvaluation() async throws {
        let source = try document("name,n\na,2\nb,3\nc,1\n")
        let cached = CsvQueryEngine(document: source)
        let uncached = CsvQueryEngine(document: source, cacheByteLimit: 1)
        let query = CsvQuery(
            headerMode: .firstRow,
            filters: [.contains(column: 0, value: "")],
            sort: CsvSort(column: 1)
        )
        let expected = try await cached.execute(query)
        let actual = try await uncached.execute(query)
        #expect(actual.totalMatches == 3)
        #expect(actual.rowIDs == [3, 1, 2])
        #expect(actual.rowIDs == expected.rowIDs)
        #expect(await uncached.cachedByteCount == 0)
    }

    @Test("列を繰り返し切り替えても保持予算内で、追い出された列の結果も変わらない")
    func cacheEvictionPreservesResultsAndBudget() async throws {
        let engine = try CsvQueryEngine(
            document: document("a,b,c\nx,3,20\ny,1,10\nz,2,30\n"),
            cacheByteLimit: 1024
        )
        for column in [1, 2, 0, 1, 2, 0] {
            let result = try await engine.execute(CsvQuery(headerMode: .firstRow, sort: CsvSort(column: column)))
            let expected = column == 1 ? [2, 3, 1] : column == 2 ? [2, 1, 3] : [1, 2, 3]
            #expect(result.rowIDs == expected)
            #expect(await engine.cachedByteCount <= 1024)
        }
    }

    @Test("取り消されたタスクはクエリもページも成功として返さない")
    func cancellationIsNotAnEmptyResult() async throws {
        let engine = try CsvQueryEngine(document: document("n\n1\n2\n"))
        let result = try await engine.execute(CsvQuery(headerMode: .firstRow))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.execute(CsvQuery(headerMode: .firstRow))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let pageTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try result.page(offset: 0, limit: 1)
        }
        await #expect(throws: CancellationError.self) { try await pageTask.value }
    }
}
