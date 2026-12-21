public extension StringChunkReader {
    /// 読み込みカーソルを進めずに、文書全体の正規化済み UTF-8 を返す。
    func completeNormalizedBytes() async throws -> [UInt8] {
        while !cache.isFullyNormalized {
            try Task.checkCancellation()
            cache.ensureNormalized(minimumLineCount: .max, minimumByteCount: cache.normalizedByteCount + 1)
            await Task.yield()
        }
        try Task.checkCancellation()
        return cache.normalizedBytes
    }
}
