import Foundation

/// 完全な CSV 文書を照会する。アクターにより列キャッシュを直列化し、MainActor では走査しない。
/// 呼び出しタスクのキャンセルを長い処理の途中でも確認する。
public actor CsvQueryEngine {
    private struct ColumnKey: Hashable {
        let index: Int
        let hasHeader: Bool
    }

    private struct ColumnPlan {
        let index: Int
        var filters: [CsvFilter]
        var sortDirection: CsvSortDirection?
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
        let plans = try planColumns(query)
        let header = try resolveHeader(query.headerMode)
        let firstDataRow = header.hasHeader ? 1 : 0
        var rowIDs = try sourceRows(firstDataRow: firstDataRow)
        var types: [Int: CsvColumnType] = [:]
        for plan in plans {
            // 一致がなくても全列の型・述語を検証する。次の列へ渡すのは型と元行番号だけ。
            types[plan.index] = try apply(plan, to: &rowIDs, hasHeader: header.hasHeader)
        }
        let metadata = try columnMetadata(header: header, preparedTypes: types)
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
                guard value.utf8.count <= CsvQueryLimits.maxFieldBytes else {
                    throw CsvQueryError.resourceLimit(.queryLiteralBytes)
                }
            case let .oneOf(_, values):
                var byteCount = 0
                for (index, value) in values.enumerated() {
                    if index.isMultiple(of: 256) { try Task.checkCancellation() }
                    let count = value.utf8.count
                    guard count <= CsvQueryLimits.maxFieldBytes else {
                        throw CsvQueryError.resourceLimit(.queryLiteralBytes)
                    }
                    guard count <= CsvQueryLimits.maxPageUTF8Bytes - byteCount else {
                        throw CsvQueryError.resourceLimit(.queryValuesBytes)
                    }
                    byteCount += count
                }
            case .isEmpty: break
            }
        }
    }

    private func planColumns(_ query: CsvQuery) throws -> [ColumnPlan] {
        var plans: [ColumnPlan] = []
        var positions: [Int: Int] = [:]
        for (index, filter) in query.filters.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard (0 ..< document.columnCount).contains(filter.column) else { throw CsvQueryError.invalidColumn }
            if let position = positions[filter.column] {
                plans[position].filters.append(filter)
            } else {
                positions[filter.column] = plans.count
                plans.append(ColumnPlan(index: filter.column, filters: [filter]))
            }
        }
        if let sort = query.sort {
            guard (0 ..< document.columnCount).contains(sort.column) else { throw CsvQueryError.invalidColumn }
            // フィルターにも使う列は最後へ移し、全述語の適用後に同じ準備済み列でソートする。
            let plan = positions[sort.column].map { plans.remove(at: $0) }
                ?? ColumnPlan(index: sort.column, filters: [])
            plans.append(ColumnPlan(index: plan.index, filters: plan.filters, sortDirection: sort.direction))
        }
        return plans
    }

    /// 列の値・キー・述語をこの呼び出しに閉じ、キャッシュ以外へ値を持ち越さない。
    private func apply(_ plan: ColumnPlan, to rows: inout [Int], hasHeader: Bool) throws -> CsvColumnType {
        try Task.checkCancellation()
        let column = try column(at: plan.index, hasHeader: hasHeader)
        let filters = try prepareFilters(plan.filters, columnType: column.type)
        try filterRows(&rows, by: filters, column: column)
        if let direction = plan.sortDirection { try sortRows(&rows, by: column, direction: direction) }
        return column.type
    }

    private func column(at index: Int, hasHeader: Bool) throws -> CsvPreparedColumn {
        let key = ColumnKey(index: index, hasHeader: hasHeader)
        if let cached = cache[key] {
            guard cached.estimatedByteCount <= workingByteLimit else {
                throw CsvQueryError.resourceLimit(.workingMemory)
            }
            return cached
        }
        let values = try document.column(at: index, maximumEstimatedBytes: workingByteLimit)
        let column = try CsvPreparedColumn(
            storage: values, firstDataRow: hasHeader ? 1 : 0, maximumEstimatedBytes: workingByteLimit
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

    private func prepareFilters(_ filters: [CsvFilter], columnType: CsvColumnType) throws -> [CsvPreparedFilter] {
        var prepared: [CsvPreparedFilter] = []
        for filter in filters {
            try Task.checkCancellation()
            switch filter {
            case let .contains(_, value): prepared.append(.contains(value))
            case let .equals(_, value): prepared.append(.equals(value))
            case let .oneOf(_, values): try prepared.append(.oneOf(valueSet(values)))
            case .isEmpty: prepared.append(.isEmpty)
            case let .number(_, comparison, value):
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let key = CsvDecimalKey(trimmed) else { throw CsvQueryError.invalidNumber }
                guard columnType == .decimal else { throw CsvQueryError.nonNumericColumn }
                prepared.append(.number(comparison, key))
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

    private func sourceRows(firstDataRow: Int) throws -> [Int] {
        var result: [Int] = []
        for record in firstDataRow ..< document.recordCount {
            if record.isMultiple(of: 256) { try Task.checkCancellation() }
            result.append(record)
        }
        try Task.checkCancellation()
        return result
    }

    private func filterRows(_ rows: inout [Int], by filters: [CsvPreparedFilter], column: CsvPreparedColumn) throws {
        guard !filters.isEmpty else { return }
        var count = 0
        for position in rows.indices {
            if position.isMultiple(of: 256) { try Task.checkCancellation() }
            let record = rows[position]
            if try matchesAll(filters, column: column, record: record) {
                rows[count] = record
                count += 1
            }
        }
        rows.removeSubrange(count ..< rows.count)
        try Task.checkCancellation()
    }

    private func matchesAll(_ filters: [CsvPreparedFilter], column: CsvPreparedColumn, record: Int) throws -> Bool {
        for (index, filter) in filters.enumerated() {
            if index % 256 == 255 { try Task.checkCancellation() }
            if !filter.matches(column: column, record: record) { return false }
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
        header: CsvHeaderDecision, preparedTypes: [Int: CsvColumnType]
    ) throws -> [CsvColumn] {
        let labels = header.hasHeader ? try document.row(at: 0) : []
        var columns: [CsvColumn] = []
        for index in 0 ..< document.columnCount {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let label = index < labels.count ? labels[index] : ""
            let type = preparedTypes[index] ?? cache[ColumnKey(index: index, hasHeader: header.hasHeader)]?.type
            columns.append(CsvColumn(
                index: index,
                name: label.isEmpty ? String(index + 1) : label,
                type: type ?? .unknown
            ))
        }
        return columns
    }
}
