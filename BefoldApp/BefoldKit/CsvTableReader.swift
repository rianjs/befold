/// 並べ替え・絞り込みを終えた表を、元のファイルと同じ形の CSV としてチャンクで読み出す。
/// viewer からは普通の段階読み込みに見えるので、追記・検索・列幅の経路をそのまま使える。
public actor CsvTableReader: ChunkedTextReading {
    public nonisolated let status: CsvTableStatus
    private let table: CsvTable
    private let rows: [Int]
    private var position = 0

    public init(table: CsvTable, query: CsvTableQuery) {
        self.table = table
        rows = table.rows(matching: query)
        status = CsvTableStatus(query: query, matched: rows.count, total: table.rowCount)
    }

    /// 読み込み結果へクエリを当てる。クエリが無いときと CSV/TSV でないときは、そのまま返す。
    /// 並べ替えは CPU を長く使うので、協調スレッドプールの外で行う。
    public static func applying(
        _ query: CsvTableQuery, to outcome: ViewerLoadPipeline.Outcome, delimiter: String?
    ) async -> ViewerLoadPipeline.Outcome {
        guard !query.isIdentity, let delimiter, case let .chunked(session, cache, _, _) = outcome,
              let source = session as? StringChunkReader,
              let bytes = try? await source.completeNormalizedBytes(), !Task.isCancelled else { return outcome }
        let reader = await withBlockingWork(qos: .userInitiated) {
            CsvTableReader(table: CsvTable(normalizedBytes: bytes, delimiter: delimiter), query: query)
        }
        let first = await reader.readNextChunk()
        return .chunked(session: reader, cache: cache, firstChunk: first.text, isAtEnd: first.isAtEnd)
    }

    public func readNextChunk() -> (text: String, isAtEnd: Bool) {
        var text = position == 0 ? table.headerText : ""
        let end = min(rows.count, position + StringChunkReader.linesPerChunk)
        while position < end, text.utf8.count < StringChunkReader.defaultMaxChunkBytes {
            text += table.rowText(rows[position])
            position += 1
        }
        return (text, position == rows.count)
    }
}
