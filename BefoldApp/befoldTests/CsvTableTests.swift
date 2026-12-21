import BefoldKit
import Foundation
import Testing

/// 並べ替えと絞り込みの結果を、表計算で期待する並びと突き合わせる。
@Suite("CSV の並べ替えと絞り込み")
struct CsvTableTests {
    /// 1 列の表を並べ替え・絞り込みして、出てきた値を返す。値は引用符で包んで渡す。
    private func values(
        _ cells: [String], sort: Bool? = nil, filter: (CsvTableQuery.Condition, String)? = nil
    ) -> [String] {
        let quoted = cells.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\",x\n" }
        let table = CsvTable(normalizedBytes: Array(("h,other\n" + quoted.joined()).utf8), delimiter: ",")
        let query = CsvTableQuery(
            sort: sort.map { CsvTableQuery.Sort(column: 0, descending: $0) },
            filters: filter.map { [CsvTableQuery.Filter(column: 0, condition: $0.0, value: $0.1)] } ?? []
        )
        return table.rows(matching: query).map { cells[$0] }
    }

    // MARK: - 並べ替え

    @Test("数として読めない値や空欄が混ざっても、数の列は数の順に並ぶ")
    func numbersSortNumericallyDespiteStrays() {
        let cells = ["10", "N/A", "9", "", "-2", "1,234", "$5", "1.5e2"]
        #expect(values(cells, sort: false) == ["-2", "$5", "9", "10", "1.5e2", "1,234", "N/A", ""])
        #expect(values(cells, sort: true) == ["1,234", "1.5e2", "10", "9", "$5", "-2", "N/A", ""])
    }

    @Test("負の数の書き方と % を読む")
    func negativeStyles() {
        let cells = ["3%", "(1,200)", "▲7", "−5", "-$2", "+1", "0"]
        #expect(values(cells, sort: false) == ["(1,200)", "▲7", "−5", "-$2", "0", "+1", "3%"])
    }

    @Test("Double で区別できない長い整数も正しく並べ、別の値と一致させない")
    func longIdentifiers() {
        let cells = ["9007199254740993", "9007199254740992", "12", "-9007199254740993", "-9007199254740992"]
        #expect(values(cells, sort: false) == [
            "-9007199254740993", "-9007199254740992", "12", "9007199254740992", "9007199254740993",
        ])
        #expect(values(cells, filter: (.equals, "9007199254740993")) == ["9007199254740993"])
    }

    @Test("文字の列は大文字小文字を区別せず、含まれる数字は数として比べる")
    func textSortsNaturally() {
        let cells = ["file10", "Banana", "file2", "apple", "", "FILE1"]
        #expect(values(cells, sort: false) == ["apple", "Banana", "FILE1", "file2", "file10", ""])
        #expect(values(cells, sort: true) == ["file10", "file2", "FILE1", "Banana", "apple", ""])
    }

    @Test("同じ値の行は、昇順でも降順でも元の順のまま並ぶ")
    func sortIsStable() {
        let table = CsvTable(normalizedBytes: Array("k,n\n1,a\n0,b\n1,c\n0,d\n".utf8), delimiter: ",")
        #expect(table.rows(matching: CsvTableQuery(sort: .init(column: 0))) == [1, 3, 0, 2])
        #expect(table.rows(matching: CsvTableQuery(sort: .init(column: 0, descending: true))) == [0, 2, 1, 3])
    }

    @Test("書き方の違う日時を時刻の順に並べる", arguments: [
        ["2026-12-21T09:00:00Z", "2026-12-21T09:30:00+01:00", "2026-12-21T08:00:00.5Z"],
        ["12/21/2026 1:05 PM", "12/21/2026 12:30 AM", "2/3/2026 11:00 PM"],
        ["Dec 21, 2026", "April 3, 2026", "21-Jan-2027"],
        ["2026年12月21日", "2026/2/3", "2025.11.30"],
        ["31/12/2025", "13/01/2026", "02/02/2026"],
    ])
    func datesSortChronologically(cells: [String]) {
        let expected: [String: [Int]] = [
            "2026-12-21T09:00:00Z": [2, 1, 0], "12/21/2026 1:05 PM": [2, 1, 0], "Dec 21, 2026": [1, 0, 2],
            "2026年12月21日": [2, 1, 0], "31/12/2025": [0, 1, 2],
        ]
        #expect(values(cells, sort: false) == expected[cells[0]]?.map { cells[$0] })
    }

    @Test("日付に似た文字列は日付として扱わない", arguments: [
        "2026-02-30", "2026-13-01", "10.0.0.12", "555-01-2345", "12:30", "2026-12", "March", "Mayor 12, 2026",
    ])
    func rejectsNonDates(text: String) {
        let sorted = values([text, "2026-01-01", "2026-01-02", "2026-01-03"], sort: true)
        #expect(sorted.last == text, "読めない値は降順でも後ろへ置く")
    }

    // MARK: - 絞り込み

    @Test("文字の条件は大文字小文字・全角半角を区別しない")
    func textConditions() {
        let cells = ["Tokyo", "ＴＯＫＹＯ Bay", "Osaka", ""]
        #expect(values(cells, filter: (.contains, "tokyo")) == ["Tokyo", "ＴＯＫＹＯ Bay"])
        #expect(values(cells, filter: (.notContains, "tokyo")) == ["Osaka", ""])
        #expect(values(cells, filter: (.equals, "TOKYO")) == ["Tokyo"])
        #expect(values(cells, filter: (.notEquals, "tokyo")) == ["ＴＯＫＹＯ Bay", "Osaka", ""])
        #expect(values(cells, filter: (.blank, "")) == [""])
        #expect(values(cells, filter: (.notBlank, "")) == ["Tokyo", "ＴＯＫＹＯ Bay", "Osaka"])
    }

    @Test("数の条件は書き方によらず大きさで比べ、空欄を含めない")
    func numericConditions() {
        let cells = ["5", "1,000", "$20", "", "n/a", "20.0"]
        #expect(values(cells, filter: (.greater, "5")) == ["1,000", "$20", "20.0"])
        #expect(values(cells, filter: (.greaterOrEqual, "1000")) == ["1,000"])
        #expect(values(cells, filter: (.lessOrEqual, "20")) == ["5", "$20", "20.0"])
        #expect(values(cells, filter: (.equals, "20")) == ["$20", "20.0"])
    }

    @Test("時刻の無い日付は、その日全体として比べる")
    func dateConditionsCoverWholeDay() {
        let cells = ["2026-12-20 23:59:59", "2026-12-21 00:00:00", "2026-12-21 15:04:05", "2026-12-22 00:00:00"]
        #expect(values(cells, filter: (.equals, "2026-12-21")) == Array(cells[1 ... 2]))
        #expect(values(cells, filter: (.greater, "2026-12-21")) == [cells[3]])
        #expect(values(cells, filter: (.lessOrEqual, "12/21/2026")) == Array(cells[0 ... 2]))
        #expect(values(cells, filter: (.greaterOrEqual, "2026-12-21 15:00")) == Array(cells[2 ... 3]))
    }

    @Test("値を入れていない条件では絞り込まない")
    func emptyValueIsIgnored() {
        let query = CsvTableQuery(filters: [.init(column: 0, condition: .equals, value: " ")])
        #expect(query.isIdentity)
        #expect(values(["a", ""], filter: (.contains, "")) == ["a", ""])
    }

    @Test("複数の列の条件は、すべてを満たす行だけを残す")
    func filtersCombine() {
        let table = CsvTable(normalizedBytes: Array("a\tb\n1\tx\n2\tx\n3\ty\n4\n".utf8), delimiter: "\t")
        let query = CsvTableQuery(
            sort: .init(column: 0, descending: true),
            filters: [.init(column: 1, condition: .equals, value: "x"), .init(column: 0, condition: .less, value: "3")]
        )
        #expect(table.rows(matching: query) == [1, 0])
        #expect(table.rows(matching: CsvTableQuery(filters: [.init(column: 1, condition: .blank)])) == [3])
        #expect(table.rows(matching: CsvTableQuery(filters: [.init(column: -1, condition: .notBlank)])) == [])
    }

    // MARK: - 読み出し

    private func text(_ csv: String, _ query: CsvTableQuery) async -> [String] {
        let table = CsvTable(normalizedBytes: Array(csv.utf8), delimiter: ",")
        let reader = CsvTableReader(table: table, query: query)
        var chunks: [String] = []
        while true {
            let chunk = await reader.readNextChunk()
            chunks.append(chunk.text)
            if chunk.isAtEnd { return chunks }
        }
    }

    @Test("引用符の中の改行と区切りを保ち、末尾に改行の無い行も 1 行として移す")
    func readerKeepsRecordsIntact() async {
        let sorted = CsvTableQuery(sort: .init(column: 0))
        #expect(await text("k,v\n2,\"a\nb,\"\"c\"\"\"\n1,z", sorted) == ["k,v\n1,z\n2,\"a\nb,\"\"c\"\"\"\n"])
        #expect(await text("k,v\n2,x\n1,\"open", sorted) == ["k,v\n1,\"open\"\n2,x\n"])
        #expect(await text("k,v", sorted) == ["k,v\n"])
        #expect(await text("", sorted) == [""])
    }

    @Test("一致する行が無くても見出しは出す")
    func readerKeepsHeaderWithoutMatches() async {
        let none = CsvTableQuery(filters: [.init(column: 0, condition: .equals, value: "9")])
        #expect(await text("k\n1\n2\n", none) == ["k\n"])
    }

    @Test("ファイル全体で並べてから、1,000 行ずつ読み出す")
    func readerChunksWholeFileOrder() async {
        let csv = "n\n" + (1 ... 2500).map { "\($0)\n" }.joined()
        let chunks = await text(csv, CsvTableQuery(sort: .init(column: 0, descending: true)))
        #expect(chunks.map { $0.split(separator: "\n").count } == [1001, 1000, 500])
        #expect(chunks[0].hasPrefix("n\n2500\n2499\n"))
        #expect(chunks[2].hasSuffix("\n2\n1\n"))
    }
}
