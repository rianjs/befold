public extension StringChunkReader {
    /// 読み込み位置を進めずに、文書全体の正規化済み UTF-8 を返す。
    /// 配列は COW で共有される。窓ごとに譲るので、途中の `readNextChunk` を待たせ続けない。
    func completeNormalizedBytes() async throws -> [UInt8] {
        while !cache.isFullyNormalized {
            try Task.checkCancellation()
            cache.ensureNormalized(minimumLineCount: .max, minimumByteCount: cache.normalizedByteCount + 1)
            await Task.yield()
        }
        return cache.normalizedBytes
    }
}
