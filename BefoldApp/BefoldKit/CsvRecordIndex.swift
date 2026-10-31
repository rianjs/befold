/// CSV の論理レコード境界だけを保持し、セル数に比例した常駐インデックスを避ける。
struct CsvRecordIndex: Sendable {
    let offsets: [Int]
    let columnCount: Int
    var recordCount: Int {
        offsets.count - 1
    }

    init(
        bytes: [UInt8], delimiter: CsvDelimiter,
        maximumRecords: Int = CsvQueryLimits.maxRecords, maximumColumns: Int = CsvQueryLimits.maxColumns,
        checkCancellation: @escaping @Sendable () throws -> Void = { try Task.checkCancellation() }
    ) throws {
        var scanner = Scanner(bytes: bytes[...], delimiter: delimiter, checkCancellation: checkCancellation)
        var starts = [0]
        var columns = 0
        var maximum = 0
        while let field = try scanner.next() {
            columns += 1
            guard columns <= maximumColumns else { throw CsvQueryError.resourceLimit(.columnCount) }
            if field.endsRecord {
                guard starts.count <= maximumRecords else { throw CsvQueryError.resourceLimit(.recordCount) }
                starts.append(scanner.position)
                maximum = max(maximum, columns)
                columns = 0
            }
        }
        try checkCancellation()
        offsets = starts
        columnCount = maximum
    }

    func range(at ordinal: Int) -> Range<Int> {
        offsets[ordinal] ..< offsets[ordinal + 1]
    }

    struct Field: Sendable {
        let range: Range<Int>
        let endsRecord: Bool
    }

    /// 行数では確認しないため、改行のない巨大なセルでもキャンセルを取りこぼさない。
    struct Checkpoint: Sendable {
        private var nextOffset: Int
        private let checkCancellation: @Sendable () throws -> Void

        init(start: Int, checkCancellation: @escaping @Sendable () throws -> Void) {
            nextOffset = start
            self.checkCancellation = checkCancellation
        }

        mutating func check(at offset: Int) throws {
            guard offset >= nextOffset else { return }
            try checkCancellation()
            nextOffset = offset + 64 * 1024
        }
    }

    /// インデックス構築とセル参照で同じ引用状態を使い、区切りの解釈が分岐しないようにする。
    struct Scanner: Sendable {
        private let bytes: ArraySlice<UInt8>
        private let delimiter: UInt8
        private var fieldStart: Int
        private var inQuotes = false
        private var hasPendingField: Bool
        private var checkpoint: Checkpoint
        private(set) var position: Int

        init(
            bytes: ArraySlice<UInt8>, delimiter: CsvDelimiter,
            checkCancellation: @escaping @Sendable () throws -> Void = { try Task.checkCancellation() }
        ) {
            self.bytes = bytes
            self.delimiter = delimiter.rawValue
            position = bytes.startIndex
            fieldStart = bytes.startIndex
            hasPendingField = !bytes.isEmpty
            checkpoint = Checkpoint(start: bytes.startIndex, checkCancellation: checkCancellation)
        }

        mutating func next() throws -> Field? {
            try checkpoint.check(at: position)
            guard hasPendingField else { return nil }
            while position < bytes.endIndex {
                try checkpoint.check(at: position)
                if inQuotes {
                    advanceQuotedByte()
                    continue
                }
                switch bytes[position] {
                case 34:
                    inQuotes = true
                    position += 1
                case delimiter:
                    return finishField(endsRecord: false)
                case 10, 13:
                    return finishField(endsRecord: true)
                default:
                    position += 1
                }
            }
            hasPendingField = false
            return Field(range: fieldStart ..< position, endsRecord: true)
        }

        private mutating func advanceQuotedByte() {
            if bytes[position] == 34 {
                if position + 1 < bytes.endIndex, bytes[position + 1] == 34 {
                    position += 2
                    return
                }
                inQuotes = false
            }
            position += 1
        }

        private mutating func finishField(endsRecord: Bool) -> Field {
            let field = Field(range: fieldStart ..< position, endsRecord: endsRecord)
            let carriageReturn = bytes[position] == 13
            position += 1
            if endsRecord, carriageReturn, position < bytes.endIndex, bytes[position] == 10 {
                position += 1
            }
            fieldStart = position
            // 末尾デリミタの後は空セルを確定するが、末尾改行の後に空レコードは足さない。
            hasPendingField = !endsRecord || position < bytes.endIndex
            return field
        }
    }
}
