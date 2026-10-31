import Foundation

/// 表示用 parseCsv と同じ順序で引用符とバックスラッシュを復号する。
/// ユーザーの検索文字列には適用せず、保存されたセル値の意味だけをここで確定する。
enum CsvCellDecoder: Sendable {
    static func decode(
        _ range: Range<Int>, in bytes: [UInt8],
        checkCancellation: @escaping @Sendable () throws -> Void = { try Task.checkCancellation() }
    ) throws -> String {
        guard range.count <= CsvQueryLimits.maxFieldBytes else { throw CsvQueryError.resourceLimit(.fieldBytes) }
        var checkpoint = CsvRecordIndex.Checkpoint(start: range.lowerBound, checkCancellation: checkCancellation)
        var cursor = range.lowerBound
        while cursor < range.upperBound {
            try checkpoint.check(at: cursor)
            if bytes[cursor] == 34 || bytes[cursor] == 92 { break }
            cursor += 1
        }
        guard cursor < range.upperBound else {
            try checkCancellation()
            return try decodeUTF8(bytes[range])
        }
        var decoded = Array(bytes[range.lowerBound ..< cursor])
        decoded.reserveCapacity(range.count)
        var inQuotes = false
        var pendingEscape = false
        while cursor < range.upperBound {
            try checkpoint.check(at: cursor)
            let byte = bytes[cursor]
            if byte == 34 {
                if inQuotes, cursor + 1 < range.upperBound, bytes[cursor + 1] == 34 {
                    append(34, to: &decoded, pendingEscape: &pendingEscape)
                    cursor += 2
                    continue
                }
                inQuotes.toggle()
            } else {
                append(byte, to: &decoded, pendingEscape: &pendingEscape)
            }
            cursor += 1
        }
        if pendingEscape { decoded.append(92) }
        try checkCancellation()
        return try decodeUTF8(decoded[...])
    }

    private static func decodeUTF8(_ bytes: ArraySlice<UInt8>) throws -> String {
        guard let value = String(bytes: bytes, encoding: .utf8) else {
            throw TextEncodingError.decodeFailed
        }
        // Foundation はセル先頭の BOM も除去するが、文書先頭以外では意味値の一部。
        // ファイルの BOM 処理は読み込み層が担うため、セル復号では勝手に正規化しない。
        return bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? "\u{FEFF}" + value : value
    }

    private static func append(_ byte: UInt8, to decoded: inout [UInt8], pendingEscape: inout Bool) {
        if pendingEscape {
            pendingEscape = false
            switch byte {
            case 110: decoded.append(10)
            case 116: decoded.append(9)
            case 114: decoded.append(13)
            case 92: decoded.append(92)
            default: decoded.append(contentsOf: [92, byte])
            }
        } else if byte == 92 {
            pendingEscape = true
        } else {
            decoded.append(byte)
        }
    }
}
