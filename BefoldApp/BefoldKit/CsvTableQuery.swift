/// CSV/TSV の表に適用する並べ替えと絞り込み。JS との間を同じ形の JSON で往復する。
/// 列番号は 0 始まり。絞り込みは AND で、列ごとに 1 つ。
public struct CsvTableQuery: Codable, Equatable, Sendable {
    public struct Sort: Codable, Equatable, Sendable {
        public let column: Int
        public let descending: Bool

        public init(column: Int, descending: Bool = false) {
            self.column = column
            self.descending = descending
        }
    }

    /// rawValue は viewer-src/csv-query.ts の選択肢と同じ。
    public enum Condition: String, Codable, CaseIterable, Sendable {
        case contains
        case notContains
        case equals
        case notEquals
        case greater
        case greaterOrEqual
        case less
        case lessOrEqual
        case blank
        case notBlank

        /// 比べる値を取らない条件か。
        var ignoresValue: Bool {
            self == .blank || self == .notBlank
        }
    }

    public struct Filter: Codable, Equatable, Sendable {
        public let column: Int
        public let condition: Condition
        public let value: String

        public init(column: Int, condition: Condition, value: String = "") {
            self.column = column
            self.condition = condition
            self.value = value
        }

        /// 値を要する条件で値が空なら、入力の途中とみなして絞り込まない。
        var isEffective: Bool {
            condition.ignoresValue || !value.allSatisfy(\.isWhitespace)
        }
    }

    public let sort: Sort?
    public let filters: [Filter]

    public init(sort: Sort? = nil, filters: [Filter] = []) {
        self.sort = sort
        self.filters = filters
    }

    /// 元の表をそのまま出せばよいか。
    public var isIdentity: Bool {
        sort == nil && !filters.contains(where: \.isEffective)
    }
}

/// 適用済みのクエリと件数。描画のたびに JS へ渡し、見出しの印と件数の表示に使う。
public struct CsvTableStatus: Encodable, Equatable, Sendable {
    public let query: CsvTableQuery
    public let matched: Int
    public let total: Int

    public init(query: CsvTableQuery, matched: Int, total: Int) {
        self.query = query
        self.matched = matched
        self.total = total
    }
}
