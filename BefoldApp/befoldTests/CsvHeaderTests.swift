@testable import BefoldKit
import Testing

@Suite
struct CsvHeaderTests {
    private func document(_ text: String, delimiter: CsvDelimiter = .comma) throws -> CsvDocument {
        try CsvDocument(normalizedBytes: Array(text.utf8), delimiter: delimiter)
    }

    private func automatic(_ text: String) throws -> CsvHeaderDecision {
        try CsvHeaderAnalyzer.resolve(document: document(text), mode: .automatic)
    }

    @Test("空ファイルを推測失敗とは区別する", arguments: [
        CsvHeaderMode.automatic, .firstRow, .none,
    ])
    func distinguishesEmptyDocument(_ mode: CsvHeaderMode) throws {
        let decision = try CsvHeaderAnalyzer.resolve(document: document(""), mode: mode)
        #expect(decision.requestedMode == mode)
        #expect(!decision.hasHeader)
        #expect(decision.reason == .empty)
    }

    @Test("先頭の明示指定は重複・空ラベルや引用内の物理改行も許す")
    func explicitHeaderUsesLogicalRecord() throws {
        let source = "\"first\nlabel\",name,name,\n1,2,3,4\n"
        let doc = try document(source)
        let decision = try CsvHeaderAnalyzer.resolve(document: doc, mode: .firstRow)
        #expect(decision.hasHeader)
        #expect(decision.reason == .explicit)
        #expect(doc.recordCount == 2)
        #expect(try doc.row(at: 0) == ["first\nlabel", "name", "name", ""])
    }

    @Test("見出しなし指定は型の対照があっても先頭をデータに残す")
    func explicitNoneOverridesTypedContrast() throws {
        let doc = try document("amount,enabled\n1,true\n2,false\n3,true\n")
        let decision = try CsvHeaderAnalyzer.resolve(document: doc, mode: .none)
        #expect(!decision.hasHeader)
        #expect(decision.reason == .explicit)
        #expect(try doc.row(at: 0) == ["amount", "enabled"])
        #expect(doc.recordCount == 4)
    }

    @Test("単一行・全テキスト・少数例・対照が 1 列だけなら自動では除外しない", arguments: [
        "name,age\n",
        "name,city\nAlice,Tokyo\nBob,Osaka\nCarol,Kyoto\n",
        "amount,enabled\n1,true\n2,false\n",
        "name,amount\nAlice,1\nBob,2\nCarol,3\n",
        "amount,enabled\n1,true\n,\n,\n",
    ])
    func keepsAmbiguousFirstRecord(_ source: String) throws {
        let decision = try automatic(source)
        #expect(!decision.hasHeader)
        #expect(decision.reason == .ambiguous)
    }

    @Test("jobs 形式の数値・真偽値・ISO の対照から見出しを判定する")
    func recognizesJobsStyleHeaderWithoutTreatingFractionsAsNumbers() throws {
        let source = """
        observed_at_utc,run_id,queue_only_excluded,quota_weight
        2026-10-31T08:52:50.110008+00:00,39074040195,True,1/3
        2026-10-31T08:52:46.955622+00:00,39631839061,False,1
        2026-10-31T08:52:46.955619+00:00,39631839067,False,10
        """
        let decision = try automatic(source)
        #expect(decision.hasHeader)
        #expect(decision.reason == .typedContrast)
        #expect(decision.requestedMode == .automatic)
    }

    @Test("TSV でも日付の形と真偽値を対照に使える")
    func recognizesTsvDateAndBooleanContrast() throws {
        let source = "date\tactive\n2026-01-01\ttrue\n2026-01-02\tfalse\n2026-01-03\ttrue\n"
        let decision = try CsvHeaderAnalyzer.resolve(document: document(source, delimiter: .tab), mode: .automatic)
        #expect(decision.hasHeader)
    }

    @Test("実際の列数・ラベル・後続値が不確かなら自動見出しにしない", arguments: [
        "amount,enabled\n1,true\n2,false,extra\n3,true\n",
        "amount,enabled\n1,true\n2\n3,true\n",
        "amount,amount\n1,2\n3,4\n5,6\n",
        "amount,\n1,true\n2,false\n3,true\n",
        "1,true\n2,false\n3,true\n4,false\n",
        "amount,enabled\n1,true\n2,false\nunknown,true\n",
        "amount,enabled\n1,true\nfalse,false\n3,true\n",
        "amount,ratio\n1,1/3\n2,1/2\n3,2/3\n",
        "amount,ratio\n1,1e3\n2,2e3\n3,3e3\n",
        "date,active\n2026-99-99,true\n2026-98-98,false\n2026-97-97,true\n",
    ])
    func rejectsWeakHeaderEvidence(_ source: String) throws {
        #expect(try !automatic(source).hasHeader)
    }

    @Test("空セルは対照から除外し、各列に 3 件以上の同じ型を要求する")
    func ignoresBlanksWithoutManufacturingEvidence() throws {
        let source = "amount,enabled\n1,true\n,\n2,false\n , \n3,true\n"
        #expect(try automatic(source).hasHeader)
    }

    @Test("自動判定の読み取りは先頭を含む 200 レコードに制限する")
    func boundsEvidenceToFirstTwoHundredRecords() throws {
        let body = String(repeating: "1,true\n", count: 199)
        let outside = "amount,enabled\n" + body + "unknown,unknown,extra\n"
        #expect(try automatic(outside).hasHeader)
        let inside = "amount,enabled\n" + String(repeating: "1,true\n", count: 198) + "unknown,unknown\n"
        #expect(try !automatic(inside).hasHeader)
    }
}
