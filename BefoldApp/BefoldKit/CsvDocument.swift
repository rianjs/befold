import Foundation

/// 完全な CSV/TSV スナップショットを元のレコード順で保持する。
/// 先頭レコードを除去しないため、ヘッダー設定を変更してもデータを読み直す必要がない。
public struct CsvDocument: Sendable {
    public let documentID: UUID
    public var recordCount: Int {
        index.recordCount
    }

    public var columnCount: Int {
        index.columnCount
    }

    private let bytes: [UInt8]
    private let delimiter: CsvDelimiter
    private let index: CsvRecordIndex

    /// 部分正規化のデータを渡さない責務は、完全なスナップショットを用意する呼び出し元に置く。
    init(normalizedBytes: [UInt8], delimiter: CsvDelimiter) throws {
        let index = try CsvRecordIndex(bytes: normalizedBytes, delimiter: delimiter)
        try Task.checkCancellation()
        documentID = UUID()
        bytes = normalizedBytes
        self.delimiter = delimiter
        self.index = index
    }

    /// 元ファイルの論理レコード番号で取得し、後方で見つかった列も空セルで補う。
    /// 並べ替え結果の位置やヘッダー設定を番号に混ぜない。
    public func row(at ordinal: Int) throws -> [String] {
        try validateRow(ordinal)
        var scanner = makeScanner(at: ordinal)
        var values: [String] = []
        values.reserveCapacity(columnCount)
        while let field = try scanner.next() {
            try values.append(CsvCellDecoder.decode(field.range, in: bytes))
        }
        while values.count < columnCount {
            if values.count.isMultiple(of: 1024) { try Task.checkCancellation() }
            values.append("")
        }
        try Task.checkCancellation()
        return values
    }

    /// ヘッダー判定の一貫性確認には、空セルで補完する前の幅を使う。
    func fieldCount(at ordinal: Int) throws -> Int {
        try validateRow(ordinal)
        var scanner = makeScanner(at: ordinal)
        var count = 0
        while try scanner.next() != nil {
            count += 1
        }
        try Task.checkCancellation()
        return count
    }

    /// クエリの列キャッシュ用に全レコードを取得し、先頭レコードの解釈は呼び出し元へ委ねる。
    func column(at column: Int, maximumEstimatedBytes: Int) throws -> CsvColumnValues {
        try Task.checkCancellation()
        guard (0 ..< columnCount).contains(column) else { throw CsvQueryError.invalidColumn }
        var budget = CsvColumnValues.Budget(limit: maximumEstimatedBytes)
        try budget.add(CsvColumnValues.columnOverhead + MemoryLayout<String>.stride * recordCount)
        var values: [String] = []
        values.reserveCapacity(recordCount)
        // Array が要求より多く予約した場合も、実際の capacity を概算へ反映する。
        try budget.add(MemoryLayout<String>.stride * (values.capacity - recordCount))
        for ordinal in 0 ..< recordCount {
            if ordinal.isMultiple(of: 256) { try Task.checkCancellation() }
            try budget.check(CsvColumnValues.stringOverhead)
            var scanner = makeScanner(at: ordinal)
            var fieldIndex = 0
            var value = ""
            while let field = try scanner.next() {
                if fieldIndex == column {
                    // CSV の復号で値は生フィールドより長くならない。復号前の上限確認に使う。
                    try budget.check(field.range.count + CsvColumnValues.stringOverhead)
                    value = try CsvCellDecoder.decode(field.range, in: bytes)
                    break
                }
                fieldIndex += 1
            }
            try budget.add(value.utf8.count + CsvColumnValues.stringOverhead)
            values.append(value)
        }
        try Task.checkCancellation()
        return CsvColumnValues(values: values, estimatedByteCount: budget.used)
    }

    private func validateRow(_ ordinal: Int) throws {
        try Task.checkCancellation()
        guard (0 ..< recordCount).contains(ordinal) else { throw CsvQueryError.invalidRow }
    }

    private func makeScanner(at ordinal: Int) -> CsvRecordIndex.Scanner {
        CsvRecordIndex.Scanner(bytes: bytes[index.range(at: ordinal)], delimiter: delimiter)
    }
}
