@testable import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

@Suite
struct CsvDocumentTests {
    @Test("空入力・空レコード・末尾区切りを区別する", arguments: [
        ("", [[String]]()),
        ("\n", [[""]]),
        ("\n\n", [[""], [""]]),
        (",", [["", ""]]),
        ("\"\"", [[""]]),
        ("a\n", [["a"]]),
        ("a\n\n", [["a"], [""]]),
        ("a,b,\n", [["a", "b", ""]]),
    ])
    func preservesRecordBoundaries(source: String, expected: [[String]]) throws {
        let document = try makeDocument(source)
        #expect(document.recordCount == expected.count)
        #expect(document.columnCount == expected.first?.count ?? 0)
        for (ordinal, row) in expected.enumerated() {
            #expect(try document.row(at: ordinal) == row)
        }
    }

    @Test("引用内の改行・区切り・二重引用符は同じセルに残る")
    func decodesQuotedMultilineFields() throws {
        let document = try makeDocument("name,note\r\n\"東京,大阪\",\"one\r\ntwo \"\"quoted\"\"\"\r\n")
        #expect(document.recordCount == 2)
        #expect(try document.row(at: 1) == ["東京,大阪", "one\r\ntwo \"quoted\""])
        #expect(try document.column(at: 1, maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes).values == [
            "note",
            "one\r\ntwo \"quoted\"",
        ])
    }

    @Test("TSV でも引用内のタブと改行を列境界にしない")
    func parsesTabSeparatedRecords() throws {
        let document = try makeDocument("id\tvalue\r1\t\"日本語\t😀\nvalue\"\r", delimiter: .tab)
        #expect(document.recordCount == 2)
        #expect(try document.row(at: 1) == ["1", "日本語\t😀\nvalue"])
    }

    @Test("引用符復号後にバックスラッシュを一度だけ展開する")
    func expandsEscapesOnceAfterQuoteDecoding() throws {
        let document = try makeDocument(#"line\nnext,tab\tend,carriage\rend,literal\\n,unknown\q,tail\"#)
        #expect(try document.row(at: 0) == [
            "line\nnext",
            "tab\tend",
            "carriage\rend",
            #"literal\n"#,
            #"unknown\q"#,
            "tail\\",
        ])
        let joinedByQuotes = try makeDocument(#"\"n",\"\"n"#)
        #expect(try joinedByQuotes.row(at: 0) == ["\n", #"\n"#])
    }

    @Test("既存トークナイザーの途中引用・閉じ忘れを許容する", arguments: [
        (#"a"b"c,d"#, [["abc", "d"]]),
        ("\"open,field\nsecond", [["open,field\nsecond"]]),
        (#"""",x"#, [["\",x"]]),
    ])
    func preservesPermissiveQuoteSemantics(source: String, expected: [[String]]) throws {
        let document = try makeDocument(source)
        #expect(document.recordCount == expected.count)
        #expect(try document.row(at: 0) == expected[0])
    }

    @Test("列数は先頭プレビューより後のレコードも含めて決まる")
    func includesLateWiderRecords() throws {
        let source = String(repeating: "one,two\n", count: 1001) + "late,wide,third\n"
        let document = try makeDocument(source)
        #expect(document.recordCount == 1002)
        #expect(document.columnCount == 3)
        #expect(try document.row(at: 0) == ["one", "two", ""])
        #expect(try document.fieldCount(at: 0) == 2)
        #expect(try document.fieldCount(at: 1001) == 3)
        let third = try document.column(at: 2, maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes).values
        #expect(third.count == 1002)
        #expect(third.first == "")
        #expect(third.last == "third")
    }

    @Test("先頭レコードもデータとして取得できるためヘッダー設定で失われない")
    func retainsFirstRecordForHeaderOverrides() throws {
        let document = try makeDocument("name,value\na,1\nb,2")
        #expect(try document.column(at: 0, maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes).values == [
            "name",
            "a",
            "b",
        ])
        #expect(try document.row(at: 0) == ["name", "value"])
    }

    @Test("元バイト列の変更は確定済みスナップショットを変えない")
    func ownsImmutableSourceSnapshot() throws {
        var bytes = Array("a,b\n1,2".utf8)
        let document = try CsvDocument(normalizedBytes: bytes, delimiter: .comma)
        let copied = document
        bytes[0] = 120
        #expect(try document.row(at: 0) == ["a", "b"])
        #expect(copied.documentID == document.documentID)
        let another = try CsvDocument(normalizedBytes: bytes, delimiter: .comma)
        #expect(another.documentID != document.documentID)
    }

    @Test("正規化済み入力の BOM 除去は文書パーサーで重ねて行わない")
    func doesNotRepeatNormalization() throws {
        let document = try makeDocument("\u{FEFF}name,value\n1,2")
        #expect(try document.row(at: 0) == ["\u{FEFF}name", "value"])
    }

    @Test("セル先頭の BOM は引用符復号後も意味値として残る")
    func preservesBOMInsideSemanticCellValues() throws {
        let document = try makeDocument("name,value\na,\u{FEFF}raw\nb,\"\u{FEFF}quoted\"\nc,\u{FEFF}\u{FEFF}two")
        #expect(try document.column(at: 1, maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes).values == [
            "value",
            "\u{FEFF}raw",
            "\u{FEFF}quoted",
            "\u{FEFF}\u{FEFF}two",
        ])
        #expect(try document.row(at: 2) == ["b", "\u{FEFF}quoted"])
    }

    @Test("不正な行・列番号を空データと混同しない")
    func rejectsInvalidIndices() throws {
        let document = try makeDocument("a,b\n1,2")
        #expect(throws: CsvQueryError.invalidRow) { try document.row(at: -1) }
        #expect(throws: CsvQueryError.invalidRow) { try document.row(at: 2) }
        #expect(throws: CsvQueryError.invalidRow) { try document.fieldCount(at: 2) }
        #expect(throws: CsvQueryError.invalidColumn) { try document.column(
            at: -1,
            maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes
        ).values }
        #expect(throws: CsvQueryError.invalidColumn) { try document.column(
            at: 2,
            maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes
        ).values }
        let empty = try makeDocument("")
        #expect(throws: CsvQueryError.invalidRow) { try empty.row(at: 0) }
        #expect(throws: CsvQueryError.invalidColumn) { try empty.column(
            at: 0,
            maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes
        ).values }
    }

    @Test("キャンセル済みタスクは構築・行取得・列取得を完了しない", testTimeLimit())
    func respectsTaskCancellation() async throws {
        let document = try makeDocument("a,b\n1,2")
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) {
                try CsvDocument(normalizedBytes: Array("a,b".utf8), delimiter: .comma)
            }
            #expect(throws: CancellationError.self) { try document.row(at: 0) }
            #expect(throws: CancellationError.self) { try document.column(
                at: 0,
                maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes
            ).values }
        }.value
    }

    @Test("巨大な引用レコード内でも走査途中のキャンセルを確認する")
    func checksCancellationInsideQuotedRecord() {
        let calls = LockedBox(0)
        let source = Array(("\"" + String(repeating: "x", count: 200_000) + "\"").utf8)
        #expect(throws: CancellationError.self) {
            try CsvRecordIndex(bytes: source, delimiter: .comma) {
                calls.update { $0 += 1 }
                let count = calls.get()
                if count == 2 { throw CancellationError() }
            }
        }
        #expect(calls.get() == 2)
    }

    @Test("巨大セルの引用符・エスケープ復号も途中でキャンセルできる")
    func checksCancellationWhileDecodingCell() {
        let calls = LockedBox(0)
        let source = Array(("\"" + String(repeating: #"\n"#, count: 100_000) + "\"").utf8)
        #expect(throws: CancellationError.self) {
            try CsvCellDecoder.decode(source.startIndex ..< source.endIndex, in: source) {
                calls.update { $0 += 1 }
                let count = calls.get()
                if count == 2 { throw CancellationError() }
            }
        }
        #expect(calls.get() == 2)
    }

    @Test("列数制限を超えた文書を部分インデックスとして返さない")
    func rejectsTooManyColumns() {
        let source = String(repeating: ",", count: CsvQueryLimits.maxColumns)
        #expect(throws: CsvQueryError.resourceLimit(.columnCount)) { try makeDocument(source) }
    }

    @Test("レコード上限の境界は末尾改行による架空レコードで超過しない")
    func enforcesRecordLimitAtLogicalBoundary() throws {
        let accepted = try CsvRecordIndex(bytes: Array("a\nb\n".utf8), delimiter: .comma, maximumRecords: 2)
        #expect(accepted.recordCount == 2)
        #expect(throws: CsvQueryError.resourceLimit(.recordCount)) {
            try CsvRecordIndex(bytes: Array("a\nb\nc".utf8), delimiter: .comma, maximumRecords: 2)
        }
    }

    @Test("セル上限を超えても全文の件数は保ち、復号時に明示的に失敗する")
    func rejectsOversizedFieldsWithoutTruncatingRecords() throws {
        let source = "small,value\nlarge," + String(repeating: "x", count: CsvQueryLimits.maxFieldBytes + 1)
        let document = try makeDocument(source)
        #expect(document.recordCount == 2)
        #expect(document.columnCount == 2)
        #expect(try document.column(at: 0, maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes).values == [
            "small",
            "large",
        ])
        #expect(throws: CsvQueryError.resourceLimit(.fieldBytes)) { try document.row(at: 1) }
        #expect(throws: CsvQueryError.resourceLimit(.fieldBytes)) { try document.column(
            at: 1,
            maximumEstimatedBytes: CsvQueryLimits.maxWorkingColumnBytes
        ).values }
        let boundary = try makeDocument(String(repeating: "x", count: CsvQueryLimits.maxFieldBytes))
        #expect(try boundary.row(at: 0).first?.utf8.count == CsvQueryLimits.maxFieldBytes)
    }

    private func makeDocument(_ source: String, delimiter: CsvDelimiter = .comma) throws -> CsvDocument {
        try CsvDocument(normalizedBytes: Array(source.utf8), delimiter: delimiter)
    }
}
