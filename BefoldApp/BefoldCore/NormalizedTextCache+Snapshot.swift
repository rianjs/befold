import Foundation

public extension NormalizedTextCache {
    /// データ全体を正規化した UTF-8。長いファイルでも途中で中断できるよう、窓ごとに譲る。
    static func normalizedBytes(of data: Data, host: LoadHost) async throws -> [UInt8] {
        try Task.checkCancellation()
        var cache = try NormalizedTextCache(data: data, normalizeFully: false, host: host)
        return try await cache.completeBytes()
    }
}

extension NormalizedTextCache {
    /// 残りを正規化し切ってから全体を返す。配列は COW で共有され、以後は追記されない。
    mutating func completeBytes() async throws -> [UInt8] {
        while !isFullyNormalized {
            try Task.checkCancellation()
            ensureNormalized(minimumLineCount: .max, minimumByteCount: normalizedByteCount + 1)
            await Task.yield()
        }
        try Task.checkCancellation()
        return normalizedBytes
    }
}
