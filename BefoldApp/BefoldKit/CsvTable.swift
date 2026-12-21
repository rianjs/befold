import Foundation

/// CSV/TSV の全体を、レコードの位置だけを索引にして持つ表。先頭のレコードを見出しとして扱う
/// (viewer のテーブル表示と同じ)。区切りと引用符の解釈は viewer-src/csv-html.ts の
/// tokenizeCsvRows / parseCsv に合わせる。
public struct CsvTable: Sendable {
    let bytes: [UInt8]
    let delimiter: UInt8
    /// 各レコードの先頭。末尾に全体の終わりを足してある。
    private let starts: [Int]
    /// 最後のレコードが引用符を閉じずに終わっているか。
    private let hasUnclosedQuote: Bool

    /// 見出しを除くレコード数。
    public var rowCount: Int {
        max(0, starts.count - 2)
    }

    /// `delimiter` は `FileType.renderLangArgument` の区切り文字。
    public init(normalizedBytes: [UInt8], delimiter: String) {
        bytes = normalizedBytes
        self.delimiter = delimiter.utf8.first ?? 0x2C
        var starts = [0]
        var inQuotes = false
        normalizedBytes.withUnsafeBufferPointer { buffer in
            for index in buffer.indices {
                // 引用符の中の "" は 2 回の反転で元に戻るので、特別に扱わなくてよい。
                if buffer[index] == 0x22 {
                    inQuotes.toggle()
                } else if buffer[index] == 0x0A, !inQuotes {
                    starts.append(index + 1)
                }
            }
        }
        if starts.last != normalizedBytes.count { starts.append(normalizedBytes.count) }
        self.starts = starts
        hasUnclosedQuote = inQuotes
    }

    /// クエリに合う行を表示順で返す。値は見出しを除いた行番号(0 始まり)。
    public func rows(matching query: CsvTableQuery) -> [Int] {
        var columns: [Int: CsvColumn] = [:]
        func column(_ index: Int) -> CsvColumn {
            if let known = columns[index] { return known }
            let made = CsvColumn(table: self, index: index)
            columns[index] = made
            return made
        }
        var rows = Array(0 ..< rowCount)
        for filter in query.filters where filter.isEffective {
            let matches = column(filter.column).predicate(for: filter)
            rows.removeAll { !matches($0) }
        }
        if let sort = query.sort { rows = column(sort.column).sorted(rows, descending: sort.descending) }
        return rows
    }

    /// 見出しの原文。改行で終わる。
    var headerText: String {
        rowCount == 0 && bytes.isEmpty ? "" : recordText(0)
    }

    /// データ行の原文。改行で終わる。
    func rowText(_ row: Int) -> String {
        recordText(row + 1)
    }

    /// 並べ替えると最後のレコードが途中へ来るので、閉じていない引用符と改行を補う。
    private func recordText(_ record: Int) -> String {
        let text = String(decoding: bytes[starts[record] ..< starts[record + 1]], as: UTF8.self)
        guard record == starts.count - 2 else { return text }
        if hasUnclosedQuote { return text + "\"\n" }
        return text.hasSuffix("\n") ? text : text + "\n"
    }

    /// 1 列の値を行の順に渡す。列の無い行には空を渡す。`body` の引数は呼び出しの間だけ有効。
    func forEachCell(in column: Int, _ body: (UnsafeBufferPointer<UInt8>) -> Void) {
        bytes.withUnsafeBufferPointer { buffer in
            for record in 1 ..< max(1, starts.count - 1) {
                let cell = Self.cell(column, in: buffer, from: starts[record], to: starts[record + 1], delimiter)
                let raw = UnsafeBufferPointer(rebasing: buffer[cell])
                guard raw.contains(where: { $0 == 0x22 || $0 == 0x5C }) else {
                    body(raw)
                    continue
                }
                Self.decoded(raw).withUnsafeBufferPointer(body)
            }
        }
    }

    private static func cell(
        _ column: Int, in buffer: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int, _ delimiter: UInt8
    ) -> Range<Int> {
        var cellStart = start
        var remaining = column
        var inQuotes = false
        for index in start ..< end {
            let byte = buffer[index]
            if byte == 0x22 {
                inQuotes.toggle()
            } else if !inQuotes, byte == delimiter || byte == 0x0A {
                if remaining == 0 { return cellStart ..< index }
                if byte == 0x0A { return index ..< index }
                remaining -= 1
                cellStart = index + 1
            }
        }
        return remaining == 0 ? cellStart ..< end : end ..< end
    }

    /// 引用符を外し、`\n` などのエスケープを展開する(csv-html.ts の unescapeCellValue と同じ)。
    private static func decoded(_ raw: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var unquoted: [UInt8] = []
        unquoted.reserveCapacity(raw.count)
        var inQuotes = false
        var index = 0
        while index < raw.count {
            if raw[index] != 0x22 {
                unquoted.append(raw[index])
            } else if inQuotes, index + 1 < raw.count, raw[index + 1] == 0x22 {
                unquoted.append(0x22)
                index += 1
            } else {
                inQuotes.toggle()
            }
            index += 1
        }
        guard unquoted.contains(0x5C) else { return unquoted }
        let escapes: [UInt8: UInt8] = [0x6E: 0x0A, 0x74: 0x09, 0x72: 0x0D, 0x5C: 0x5C]
        var result: [UInt8] = []
        index = 0
        while index < unquoted.count {
            if unquoted[index] == 0x5C, index + 1 < unquoted.count, let byte = escapes[unquoted[index + 1]] {
                result.append(byte)
                index += 2
            } else {
                result.append(unquoted[index])
                index += 1
            }
        }
        return result
    }
}

public extension FileType {
    /// CSV/TSV の区切り文字。ほかの種別では nil。
    var csvDelimiter: String? {
        guard case let .csv(delimiter) = self else { return nil }
        return delimiter
    }
}
