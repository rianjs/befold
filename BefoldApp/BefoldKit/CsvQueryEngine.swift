import Foundation

/// 完全な CSV 文書を照会する。アクターにより列キャッシュを直列化し、MainActor では走査しない。
/// 呼び出しタスクのキャンセルを長い処理の途中でも確認する。
public actor CsvQueryEngine {
    private struct ColumnKey: Hashable {
        let index: Int
        let hasHeader: Bool
    }

    private let document: CsvDocument
    private let cacheByteLimit: Int
    private let workingByteLimit: Int
    private var cache: [ColumnKey: CsvPreparedColumn] = [:]
    private var automaticHeader: CsvHeaderDecision?
    /// キャッシュ保持量の契約を検査するため internal。作業中の一時配列は含まない。
    private(set) var cachedByteCount = 0

    public init(document: CsvDocument, cacheByteLimit: Int = 64 * 1024 * 1024) {
        self.document = document
        self.cacheByteLimit = max(0, cacheByteLimit)
        workingByteLimit = CsvQueryLimits.maxWorkingColumnBytes
    }

    /// 巨大な割り当てを作らずに作業予算の境界を検査する internal の入口。
    init(document: CsvDocument, cacheByteLimit: Int, workingByteLimit: Int) {
        self.document = document
        self.cacheByteLimit = max(0, cacheByteLimit)
        self.workingByteLimit = max(0, workingByteLimit)
    }

    /// 不変文書の全レコードに適用し、完全な件数と順序が確定した結果だけを返す。
    public func execute(_ query: CsvQuery) throws -> CsvQueryResult {
        try Task.checkCancellation()
        try validateLiterals(query.filters)
        let header = try resolveHeader(query.headerMode)
        let firstDataRow = header.hasHeader ? 1 : 0
        let columns = try prepareColumns(query, hasHeader: header.hasHeader)
        let filters = try prepareFilters(query.filters, columns: columns)
        var rowIDs = try matchingRows(firstDataRow: firstDataRow, filters: filters)
        if let sort = query.sort, let column = columns[sort.column] {
            try sortRows(&rowIDs, by: column, direction: sort.direction)
        }
        let metadata = try columnMetadata(header: header, prepared: columns)
        try Task.checkCancellation()
        return CsvQueryResult(
            queryID: UUID(), header: header, columns: metadata,
            totalDataRows: document.recordCount - firstDataRow,
            document: document, rowIDs: rowIDs
        )
    }

    private func resolveHeader(_ mode: CsvHeaderMode) throws -> CsvHeaderDecision {
        if mode == .automatic, let automaticHeader { return automaticHeader }
        let decision = try CsvHeaderAnalyzer.resolve(document: document, mode: mode)
        try Task.checkCancellation()
        if mode == .automatic { automaticHeader = decision }
        return decision
    }

    private func validateLiterals(_ filters: [CsvFilter]) throws {
        for filter in filters {
            try Task.checkCancellation()
            switch filter {
            case let .contains(_, value), let .equals(_, value), let .number(_, _, value):
                guard value.utf8.count <= CsvQueryLimits.maxFieldBytes else { throw CsvQueryError.resourceLimit }
            case let .oneOf(_, values):
                var byteCount = 0
                for (index, value) in values.enumerated() {
                    if index.isMultiple(of: 256) { try Task.checkCancellation() }
                    let count = value.utf8.count
                    guard count <= CsvQueryLimits.maxFieldBytes else { throw CsvQueryError.resourceLimit }
                    guard count <= CsvQueryLimits.maxPageUTF8Bytes - byteCount else {
                        throw CsvQueryError.resourceLimit
                    }
                    byteCount += count
                }
            case .isEmpty: break
            }
        }
    }

    private func prepareColumns(_ query: CsvQuery, hasHeader: Bool) throws -> [Int: CsvPreparedColumn] {
        var indices = Set<Int>()
        for (index, filter) in query.filters.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            indices.insert(filter.column)
        }
        if let sort = query.sort { indices.insert(sort.column) }
        // ソート順に固定し、複数の列があるクエリのキャッシュ保持方針を再現可能にする。
        let ordered = indices.sorted()
        for index in ordered {
            guard (0 ..< document.columnCount).contains(index) else { throw CsvQueryError.invalidColumn }
        }
        var prepared: [Int: CsvPreparedColumn] = [:]
        var remainingBytes = workingByteLimit
        for index in ordered {
            try Task.checkCancellation()
            let column = try column(at: index, hasHeader: hasHeader, maximumEstimatedBytes: remainingBytes)
            remainingBytes -= column.estimatedByteCount
            prepared[index] = column
        }
        return prepared
    }

    private func column(at index: Int, hasHeader: Bool, maximumEstimatedBytes: Int) throws -> CsvPreparedColumn {
        let key = ColumnKey(index: index, hasHeader: hasHeader)
        if let cached = cache[key] {
            guard cached.estimatedByteCount <= maximumEstimatedBytes else { throw CsvQueryError.resourceLimit }
            return cached
        }
        let values = try document.column(at: index, maximumEstimatedBytes: maximumEstimatedBytes)
        let column = try CsvPreparedColumn(
            storage: values, firstDataRow: hasHeader ? 1 : 0, maximumEstimatedBytes: maximumEstimatedBytes
        )
        try Task.checkCancellation()
        // 大きすぎる列はこの要求の間だけ使う。描画済み部分へ範囲を狭めることはしない。
        guard column.estimatedByteCount <= cacheByteLimit else { return column }
        if column.estimatedByteCount > cacheByteLimit - cachedByteCount {
            cache.removeAll(keepingCapacity: false)
            cachedByteCount = 0
        }
        cache[key] = column
        cachedByteCount += column.estimatedByteCount
        return column
    }

    private func prepareFilters(
        _ filters: [CsvFilter], columns: [Int: CsvPreparedColumn]
    ) throws -> [CsvPreparedFilter] {
        var prepared: [CsvPreparedFilter] = []
        for filter in filters {
            try Task.checkCancellation()
            guard let column = columns[filter.column] else { throw CsvQueryError.invalidColumn }
            switch filter {
            case let .contains(_, value): prepared.append(.contains(column, value))
            case let .equals(_, value): prepared.append(.equals(column, value))
            case let .oneOf(_, values): try prepared.append(.oneOf(column, valueSet(values)))
            case .isEmpty: prepared.append(.isEmpty(column))
            case let .number(_, comparison, value):
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let key = CsvDecimalKey(trimmed) else { throw CsvQueryError.invalidNumber }
                guard column.type == .decimal else { throw CsvQueryError.nonNumericColumn }
                prepared.append(.number(column, comparison, key))
            }
        }
        return prepared
    }

    private func valueSet(_ values: [String]) throws -> Set<String> {
        var result = Set<String>()
        for (index, value) in values.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            result.insert(value)
        }
        return result
    }

    private func matchingRows(firstDataRow: Int, filters: [CsvPreparedFilter]) throws -> [Int] {
        var result: [Int] = []
        for record in firstDataRow ..< document.recordCount {
            if record.isMultiple(of: 256) { try Task.checkCancellation() }
            if try matchesAll(filters, record: record) { result.append(record) }
        }
        try Task.checkCancellation()
        return result
    }

    private func matchesAll(_ filters: [CsvPreparedFilter], record: Int) throws -> Bool {
        for (index, filter) in filters.enumerated() {
            if index % 256 == 255 { try Task.checkCancellation() }
            if !filter.matches(record: record) { return false }
        }
        return true
    }

    private func sortRows(
        _ rows: inout [Int], by column: CsvPreparedColumn, direction: CsvSortDirection
    ) throws {
        var comparisons = 0
        try rows.sort { left, right in
            comparisons += 1
            if comparisons.isMultiple(of: 1024) { try Task.checkCancellation() }
            return column.precedes(left, right, direction: direction)
        }
        try Task.checkCancellation()
    }

    private func columnMetadata(
        header: CsvHeaderDecision, prepared: [Int: CsvPreparedColumn]
    ) throws -> [CsvColumn] {
        let labels = header.hasHeader ? try document.row(at: 0) : []
        var columns: [CsvColumn] = []
        for index in 0 ..< document.columnCount {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let label = index < labels.count ? labels[index] : ""
            let type = prepared[index]?.type ?? cache[ColumnKey(index: index, hasHeader: header.hasHeader)]?.type
            columns.append(CsvColumn(
                index: index,
                name: label.isEmpty ? String(index + 1) : label,
                type: type ?? .unknown
            ))
        }
        return columns
    }
}
