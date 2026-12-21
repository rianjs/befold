import Foundation

/// 大文字と小文字、全角と半角を区別しない形にした 1 列分の文字。
/// 行ごとに String を持つと 100 万行で割り当てが重いので、1 本のバイト列に詰める。
struct CsvFoldedTexts {
    private var bytes: [UInt8] = []
    private var ends: [Int] = [0]

    static func folded(_ text: String) -> [UInt8] {
        Array(text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).utf8)
    }

    mutating func append(_ cell: UnsafeBufferPointer<UInt8>) {
        let cell = cell.trimmed
        if cell.allSatisfy({ $0 < 0x80 }) {
            for byte in cell {
                bytes.append((0x41 ... 0x5A).contains(byte) ? byte + 0x20 : byte)
            }
        } else {
            bytes.append(contentsOf: Self.folded(String(decoding: cell, as: UTF8.self)))
        }
        ends.append(bytes.count)
    }

    func isBlank(_ row: Int) -> Bool {
        ends[row] == ends[row + 1]
    }

    func contains(_ needle: [UInt8], at row: Int) -> Bool {
        bytes.withUnsafeBytes { buffer in
            let count = ends[row + 1] - ends[row]
            guard count >= needle.count, let base = buffer.baseAddress else { return needle.isEmpty }
            return memmem(base + ends[row], count, needle, needle.count) != nil
        }
    }

    func compare(_ row: Int, with value: [UInt8]) -> ComparisonResult {
        bytes.withUnsafeBufferPointer { buffer in
            value.withUnsafeBufferPointer { Self.compare(text(row, in: buffer), $0) }
        }
    }

    func compare(_ left: Int, _ right: Int) -> ComparisonResult {
        bytes.withUnsafeBufferPointer { Self.compare(text(left, in: $0), text(right, in: $0)) }
    }

    func sorted(_ rows: [Int], descending: Bool) -> [Int] {
        let wanted: ComparisonResult = descending ? .orderedDescending : .orderedAscending
        return bytes.withUnsafeBufferPointer { buffer in
            rows.sorted { left, right in
                let result = Self.compare(text(left, in: buffer), text(right, in: buffer))
                return result == .orderedSame ? left < right : result == wanted
            }
        }
    }

    private func text(_ row: Int, in buffer: UnsafeBufferPointer<UInt8>) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(rebasing: buffer[ends[row] ..< ends[row + 1]])
    }

    /// 数字の並びは数として比べる(`file2` は `file10` より前)。
    private static func compare(
        _ left: UnsafeBufferPointer<UInt8>, _ right: UnsafeBufferPointer<UInt8>
    ) -> ComparisonResult {
        var leftIndex = 0
        var rightIndex = 0
        while leftIndex < left.count, rightIndex < right.count {
            if isDigit(left[leftIndex]), isDigit(right[rightIndex]) {
                let leftDigits = digits(in: left, at: &leftIndex)
                let rightDigits = digits(in: right, at: &rightIndex)
                if leftDigits.count != rightDigits.count {
                    return leftDigits.count < rightDigits.count ? .orderedAscending : .orderedDescending
                }
                for (one, other) in zip(leftDigits, rightDigits) where one != other {
                    return one < other ? .orderedAscending : .orderedDescending
                }
            } else {
                let (one, other) = (left[leftIndex], right[rightIndex])
                if one != other { return one < other ? .orderedAscending : .orderedDescending }
                leftIndex += 1
                rightIndex += 1
            }
        }
        if leftIndex < left.count { return .orderedDescending }
        return rightIndex < right.count ? .orderedAscending : .orderedSame
    }

    /// 先頭の 0 を除いた数字の並び。`index` をその直後へ進める。
    private static func digits(
        in text: UnsafeBufferPointer<UInt8>, at index: inout Int
    ) -> Slice<UnsafeBufferPointer<UInt8>> {
        while index < text.count, text[index] == 0x30 {
            index += 1
        }
        let start = index
        while index < text.count, isDigit(text[index]) {
            index += 1
        }
        return text[start ..< index]
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte)
    }
}
