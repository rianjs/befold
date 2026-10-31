/// ファイル全体に適用するクエリ。複数の述語は AND で結ぶ。
public struct CsvQuery: Sendable, Equatable {
    public var headerMode: CsvHeaderMode
    public var filters: [CsvFilter]
    public var sort: CsvSort?

    public init(headerMode: CsvHeaderMode = .automatic, filters: [CsvFilter] = [], sort: CsvSort? = nil) {
        self.headerMode = headerMode
        self.filters = filters
        self.sort = sort
    }
}

/// 列番号はゼロ始まり。文字列は CSV デコード後・表示書式適用前の値と照合する。
public enum CsvFilter: Sendable, Equatable {
    case contains(column: Int, value: String)
    case equals(column: Int, value: String)
    case oneOf(column: Int, values: [String])
    case isEmpty(column: Int)
    case number(column: Int, comparison: CsvNumberComparison, value: String)
}

/// 十進数の正確な比較。範囲は上下限の二つの述語で表せる。
public enum CsvNumberComparison: Sendable {
    case lessThan
    case lessThanOrEqual
    case equal
    case greaterThanOrEqual
    case greaterThan
}

/// 同値のレコードは方向によらず元の順序を保ち、空値は最後に置く。
public struct CsvSort: Sendable, Equatable {
    public let column: Int
    public let direction: CsvSortDirection

    public init(column: Int, direction: CsvSortDirection = .ascending) {
        self.column = column
        self.direction = direction
    }
}

/// レコードを並べる方向。
public enum CsvSortDirection: Sendable {
    case ascending
    case descending
}
