@testable import befold
import BefoldKit
import BefoldTestSupport
import Foundation
import Testing

@Suite("文書への CSV クエリの適用")
@MainActor
struct DocumentSourceCsvQueryTests {
    private let file = URL(fileURLWithPath: "/files/data.csv")
    private let descending = CsvTableQuery(sort: .init(column: 0, descending: true))

    private func open(
        _ text: String, onChangeBox: LockedBox<(@MainActor @Sendable () -> Void)?>? = nil
    ) async -> (DocumentSource, InMemoryFileReader) {
        let reader = InMemoryFileReader()
        reader.setFile(text, at: file)
        let source = makeSource(reader: reader, onChangeBox: onChangeBox)
        await openAndLoad(source, file)
        return (source, reader)
    }

    @Test("並べ替えを当てると先頭から描き直し、外すと元の内容へ戻る")
    func appliesAndClears() async {
        let (source, _) = await open("n\n1\n3\n2\n")
        source.setCsvQuery(descending, documentID: 1)
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n3\n2\n1\n")
        #expect(source.contentState.csvStatus == CsvTableStatus(query: descending, matched: 3, total: 3))

        source.setCsvQuery(CsvTableQuery(), documentID: 1)
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n1\n3\n2\n")
        #expect(source.contentState.csvStatus == nil)
        source.close()
    }

    @Test("ファイルが書き換わっても並べ替えを保つ")
    func survivesLiveReload() async {
        let onChange = LockedBox<(@MainActor @Sendable () -> Void)?>(nil)
        let (source, reader) = await open("n\n1\n3\n", onChangeBox: onChange)
        source.setCsvQuery(descending, documentID: 1)
        // 着地の前に、同じ内容の再読込に追い越されても失われない。
        onChange.get()?()
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n3\n1\n")

        reader.setFile("n\n1\n3\n9\n", at: file)
        onChange.get()?()
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n9\n3\n1\n")
        source.close()
    }

    @Test("ソース表示の間は元の順で見せ、表へ戻ると並べ替えも戻る")
    func sourceViewShowsFileOrder() async {
        let (source, _) = await open("n\n1\n3\n")
        source.setCsvQuery(descending, documentID: 1)
        await awaitLoad(source)
        source.setCsvSourceShown(true)
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n1\n3\n")
        source.setCsvSourceShown(false)
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n3\n1\n")
        source.close()
    }

    @Test("別の文書の操作は捨て、文書を切り替えると解除する")
    func isScopedToDocument() async {
        let (source, reader) = await open("n\n1\n3\n")
        source.setCsvQuery(descending, documentID: 2)
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n1\n3\n")

        source.setCsvQuery(descending, documentID: 1)
        await awaitLoad(source)
        let other = URL(fileURLWithPath: "/files/other.csv")
        reader.setFile("n\n5\n7\n", at: other)
        source.openFile(other, documentID: 2)
        await awaitLoad(source)
        #expect(source.contentState.content == "n\n5\n7\n")
        #expect(source.contentState.csvStatus == nil)
        source.close()
    }

    @Test("続きの読み込みも並べ替えた順で進む")
    func loadMoreFollowsQuery() async {
        let (source, _) = await open("n\n" + (1 ... 1500).map { "\($0)\n" }.joined())
        source.setCsvQuery(descending, documentID: 1)
        await awaitLoad(source)
        #expect(source.contentState.isTruncated)
        let more = await source.loadMoreLines()
        #expect(more?.chunk.hasPrefix("500\n499\n") == true)
        #expect(more?.isTruncated == false)
        source.close()
    }
}
