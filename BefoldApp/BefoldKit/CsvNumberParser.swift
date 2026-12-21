import Foundation

/// 表計算で数として扱う書き方を読む。`-1,234.5` / `$1,234` / `(1,234)` / `▲1,234` / `45%` / `1.5e3`。
/// `%` は値を変えずに読む(`45%` は 45)。桁区切りは 3 桁ごとのカンマだけを認める。
enum CsvNumberParser {
    private static let currencies: [[UInt8]] = ["$", "€", "£", "¥", "¥"].map { Array($0.utf8) }
    private static let minusSigns: [[UInt8]] = ["-", "−", "▲", "△"].map { Array($0.utf8) }

    static func parse(_ text: UnsafeBufferPointer<UInt8>) -> Double? {
        var text = text[...]
        var isNegative = false
        if text.first == 0x28, text.last == 0x29 {
            text = text.dropFirst().dropLast()
            isNegative = true
        }
        guard let first = text.first, !(0x61 ... 0x7A).contains(first | 0x20) else { return nil }
        if dropPrefix(minusSigns, from: &text) {
            guard !isNegative else { return nil }
            isNegative = true
        } else if text.first == 0x2B {
            text = text.dropFirst()
        }
        if dropPrefix(currencies, from: &text), !isNegative { isNegative = dropPrefix(minusSigns, from: &text) }
        if text.last == 0x25 { text = text.dropLast() }
        guard let value = magnitude(text) else { return nil }
        return isNegative ? -value : value
    }

    private static func dropPrefix(
        _ prefixes: [[UInt8]], from text: inout Slice<UnsafeBufferPointer<UInt8>>
    ) -> Bool {
        guard let first = text.first, !(0x30 ... 0x39).contains(first) else { return false }
        for prefix in prefixes where text.starts(with: prefix) {
            text = text.dropFirst(prefix.count)
            return true
        }
        return false
    }

    /// 符号と記号を除いた残り。15 桁までは整数のまま積み、それを超えるか指数があれば Double に任せる。
    private static func magnitude(_ text: Slice<UnsafeBufferPointer<UInt8>>) -> Double? {
        let exponent = text.firstIndex { $0 | 0x20 == 0x65 }
        let decimal = text[..<(exponent ?? text.endIndex)]
        let point = decimal.firstIndex(of: 0x2E) ?? decimal.endIndex
        let whole = decimal[..<point]
        let fraction = decimal[point...].dropFirst()
        guard isWhole(whole), fraction.allSatisfy(isDigit), !(whole.isEmpty && fraction.isEmpty) else { return nil }
        if let exponent, !isExponent(text[exponent...].dropFirst()) { return nil }
        guard exponent == nil, whole.count + fraction.count <= 15 else {
            return Double(String(decoding: text.filter { $0 != 0x2C }, as: UTF8.self))
        }
        var mantissa = 0
        for byte in whole where byte != 0x2C {
            mantissa = mantissa * 10 + Int(byte - 0x30)
        }
        for byte in fraction {
            mantissa = mantissa * 10 + Int(byte - 0x30)
        }
        return Double(mantissa) / powersOfTen[fraction.count]
    }

    private static let powersOfTen: [Double] = (0 ... 15).map { pow(10, Double($0)) }

    /// 数字だけか、3 桁ごとにカンマで区切った整数。
    private static func isWhole(_ text: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        guard text.contains(0x2C) else { return text.allSatisfy(isDigit) }
        let groups = text.split(separator: 0x2C, omittingEmptySubsequences: false)
        return (1 ... 3).contains(groups[0].count) && groups.dropFirst().allSatisfy { $0.count == 3 }
            && groups.allSatisfy { $0.allSatisfy(isDigit) }
    }

    private static func isExponent(_ text: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
        let digits = text.first == 0x2B || text.first == 0x2D ? text.dropFirst() : text
        return !digits.isEmpty && digits.allSatisfy(isDigit)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte)
    }
}
