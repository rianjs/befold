import Foundation

/// CSV の十進数を丸めずに比較するキー。原文の表示と列型の推測は呼び出し側が持つ。
///
/// 文法は ASCII の `[+-]?[0-9]+(?:\.[0-9]+)?` に限定する。空白の除去、指数、
/// 桁区切り、分数はここで解釈しない。Double や Decimal の精度・桁数上限を使わず、
/// 符号、整数部の有効桁数、正規化した数字列だけで大小を決める。
struct CsvDecimalKey: Sendable, Equatable, Comparable {
    private let digits: String
    private let integerDigits: Int
    private let isNegative: Bool

    init?(_ text: String) {
        let bytes = Array(text.utf8)
        guard let parts = Self.parseParts(bytes) else { return nil }
        var firstInteger = parts.start
        while firstInteger < parts.point, bytes[firstInteger] == 48 {
            firstInteger += 1
        }
        var fractionEnd = bytes.count
        if parts.point < bytes.count {
            while fractionEnd > parts.point + 1, bytes[fractionEnd - 1] == 48 {
                fractionEnd -= 1
            }
        }
        var normalized = Array(bytes[firstInteger ..< parts.point])
        if parts.point < bytes.count {
            normalized.append(contentsOf: bytes[(parts.point + 1) ..< fractionEnd])
        }
        // 構文検証で ASCII 数字以外を排除済み。不正バイトを代替文字へ置換しない。
        guard let normalizedDigits = String(bytes: normalized, encoding: .utf8) else {
            preconditionFailure("Normalized decimal digits must be ASCII")
        }
        digits = normalizedDigits
        integerDigits = parts.point - firstInteger
        isNegative = !normalized.isEmpty && parts.negative
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.isNegative != rhs.isNegative { return lhs.isNegative }
        if lhs.integerDigits != rhs.integerDigits {
            return lhs.isNegative ? lhs.integerDigits > rhs.integerDigits : lhs.integerDigits < rhs.integerDigits
        }
        // 数字は ASCII のみ。小数末尾のゼロを除いているので、同じ整数桁数では
        // 短い接頭辞の値が小さくなり、文字列比較が正確な数値比較になる。
        return lhs.isNegative ? lhs.digits > rhs.digits : lhs.digits < rhs.digits
    }

    /// 列型の推測用。`01` / `-001.2` は識別子の可能性があるが `0.5` は該当しない。
    /// 文法検証・空白除去は別途行う。比較キーにこの情報を含めず `001 == 1` を保つ。
    static func hasLeadingZeros(_ text: String) -> Bool {
        var bytes = text.utf8.makeIterator()
        var first = bytes.next()
        if first == 43 || first == 45 { first = bytes.next() }
        guard first == 48, let second = bytes.next() else { return false }
        return second >= 48 && second <= 57
    }

    /// キャッシュ予算のための保守的な見積もり。構造体と数字列、割当て余白を含む。
    /// 小さな文字列のインライン格納も多めに数える。プロセスの実 RSS ではない。
    var estimatedByteCount: Int {
        MemoryLayout<Self>.stride + digits.utf8.count + 32
    }

    private struct Parts: Sendable {
        let start: Int
        let point: Int
        let negative: Bool
    }

    private static func parseParts(_ bytes: [UInt8]) -> Parts? {
        guard let first = bytes.first else { return nil }
        let hasSign = first == 43 || first == 45
        let start = hasSign ? 1 : 0
        guard start < bytes.count else { return nil }
        var point = bytes.count
        for index in start ..< bytes.count {
            let byte = bytes[index]
            if byte >= 48, byte <= 57 { continue }
            guard byte == 46, point == bytes.count else { return nil }
            guard index > start, index + 1 < bytes.count else { return nil }
            point = index
        }
        return Parts(start: start, point: point, negative: first == 45)
    }
}
