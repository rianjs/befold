import Foundation

public extension StringChunkReader {
    /// 読み込みカーソルを進めず、元ファイル全体の CSV/TSV スナップショットを作る。
    /// 正規化済みバイト列は COW で共有し、二つ目の増分キャッシュを作らない。
    func csvDocument(delimiter: CsvDelimiter) async throws -> CsvDocument {
        while !cache.isFullyNormalized {
            try Task.checkCancellation()
            cache.ensureNormalized(minimumLineCount: .max, minimumByteCount: cache.normalizedByteCount + 1)
            await Task.yield()
        }
        try Task.checkCancellation()
        return try CsvDocument(normalizedBytes: cache.completeSnapshotBytes, delimiter: delimiter)
    }
}
