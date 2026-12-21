@testable import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

/// CSV の全量読み込みが既存の復号とチャンクカーソルを壊さないことを検証する。
@Suite(testTimeLimit())
struct CsvSnapshotLoaderTests {
    @Test("UTF-16 BOM と CRLF を既存の復号経路で正規化する")
    func decodesUTF16AndNormalizesQuotedNewlines() async throws {
        let text = "name,value\r\n\"a\r\nb\",2\r\n"
        var data = Data([0xFF, 0xFE])
        try data.append(#require(text.data(using: .utf16LittleEndian)))
        let document = try await CsvDocument.load(data: data)
        #expect(document.recordCount == 2)
        #expect(try document.row(at: 1) == ["a\nb", "2"])
    }

    @Test("全量スナップショットを作っても表示用の次チャンクは変わらない")
    func snapshotDoesNotAdvanceReaderCursor() async throws {
        let source = "name,value\n" + (0 ..< 1300).map {
            "record\($0),\(String(repeating: "x", count: 2100))\n"
        }.joined()
        let cache = try NormalizedTextCache(data: Data(source.utf8), normalizeFully: false, host: .app)
        let reader = StringChunkReader(cache: cache, respectsCSVQuotes: true)
        let reference = StringChunkReader(cache: cache, respectsCSVQuotes: true)
        let first = await reader.readNextChunk()
        let referenceFirst = await reference.readNextChunk()
        #expect(first.text == referenceFirst.text)
        #expect(!first.isAtEnd)
        let document = try await reader.csvDocument(delimiter: .comma)
        #expect(document.recordCount == 1301)
        #expect(try document.row(at: 1300).first == "record1299")
        let next = await reader.readNextChunk()
        let expected = await reference.readNextChunk()
        #expect(next.text == expected.text)
        #expect(next.isAtEnd == expected.isAtEnd)
    }

    @Test("キャンセル済みの読み込みは完成した結果を返さない")
    func cancelledLoadThrows() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CsvDocument.load(data: Data("a,1\n".utf8))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
