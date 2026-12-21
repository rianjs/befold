import Foundation

public extension CsvDocument {
    /// 全ファイルの復号・正規化・索引化を専用 actor で行う。表示済み範囲には依存しない。
    static func load(data: Data, delimiter: CsvDelimiter = .comma) async throws -> CsvDocument {
        try await CsvSnapshotLoader().document(data: data, delimiter: delimiter)
    }

    /// ファイルを読み込んで不変スナップショットを作る。読み込み前後に既存のサイズ上限を守る。
    static func load(contentsOf url: URL, delimiter: CsvDelimiter = .comma) async throws -> CsvDocument {
        try Task.checkCancellation()
        let result: Result<Data, Error> = await withBlockingWork {
            Result {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                let byteCount = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                if byteCount > LoadHost.app.sizeLimit(for: .chunkedText) {
                    throw NormalizedTextCacheError.fileTooLarge
                }
                return try Data(contentsOf: url)
            }
        }
        try Task.checkCancellation()
        return try await load(data: result.get(), delimiter: delimiter)
    }
}

/// 既存のエンコーディング判定・サイズ上限を通した CSV スナップショット生成。
/// MainActor から呼ばれても、重い処理はこの actor 上で行う。
private actor CsvSnapshotLoader {
    func document(data: Data, delimiter: CsvDelimiter) async throws -> CsvDocument {
        let bytes = try await NormalizedTextCache.normalizedBytes(of: data, host: .app)
        return try CsvDocument(normalizedBytes: bytes, delimiter: delimiter)
    }
}
