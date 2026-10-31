import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

/// 実ファイルの読み込みと、不変スナップショットの寿命を検証する。
@Suite(testTimeLimit())
struct CsvSnapshotLoaderIntegrationTests {
    @Test("ファイル読み込みは全レコードを取得し、元ファイルを書き換えない")
    func fileSnapshotIsCompleteAndImmutable() async throws {
        let temporary = try TempDir()
        defer { withExtendedLifetime(temporary) {} }
        let data = Data("name\tvalue\r\na\t2\r\nb\t1\r\n".utf8)
        let url = try temporary.file(named: "records.tsv", data: data)

        let document = try await CsvDocument.load(contentsOf: url, delimiter: .tab)
        #expect(document.recordCount == 3)
        #expect(try document.row(at: 2) == ["b", "1"])
        #expect(try Data(contentsOf: url) == data)

        // 読み込み後に元ファイルを変更しても、既に返した文書の値は変わらない。
        try Data("changed".utf8).write(to: url)
        #expect(try document.row(at: 2) == ["b", "1"])
    }
}
