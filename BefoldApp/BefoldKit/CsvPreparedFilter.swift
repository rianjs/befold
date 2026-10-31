/// 入力の検証と数値リテラルの解析を済ませた述語。レコードごとに再解析しない。
enum CsvPreparedFilter: Sendable {
    case contains(CsvPreparedColumn, String)
    case equals(CsvPreparedColumn, String)
    case oneOf(CsvPreparedColumn, Set<String>)
    case isEmpty(CsvPreparedColumn)
    case number(CsvPreparedColumn, CsvNumberComparison, CsvDecimalKey)

    func matches(record: Int) -> Bool {
        switch self {
        case let .contains(column, value): value.isEmpty || column.values[record].contains(value)
        case let .equals(column, value): column.values[record] == value
        case let .oneOf(column, values): values.contains(column.values[record])
        case let .isEmpty(column): column.values[record].isEmpty
        case let .number(column, comparison, value):
            column.decimals[record].map { Self.compare($0, comparison, value) } ?? false
        }
    }

    private static func compare(
        _ left: CsvDecimalKey, _ comparison: CsvNumberComparison, _ right: CsvDecimalKey
    ) -> Bool {
        switch comparison {
        case .lessThan: left < right
        case .lessThanOrEqual: left <= right
        case .equal: left == right
        case .greaterThanOrEqual: left >= right
        case .greaterThan: left > right
        }
    }
}

extension CsvFilter {
    /// 全述語の列を先に検証するための共通入口。結果が空でも不正入力を黙認しない。
    var column: Int {
        switch self {
        case let .contains(column, _), let .equals(column, _), let .oneOf(column, _),
             let .isEmpty(column), let .number(column, _, _): column
        }
    }
}
