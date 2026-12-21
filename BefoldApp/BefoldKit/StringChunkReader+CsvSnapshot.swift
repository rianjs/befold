public extension StringChunkReader {
    /// 読み込みカーソルを進めず、元ファイル全体の CSV/TSV スナップショットを作る。
    /// 正規化済みバイト列は COW で共有し、二つ目の増分キャッシュを作らない。
    func csvDocument(delimiter: CsvDelimiter) async throws -> CsvDocument {
        try await CsvDocument(normalizedBytes: completeNormalizedBytes(), delimiter: delimiter)
    }
}
