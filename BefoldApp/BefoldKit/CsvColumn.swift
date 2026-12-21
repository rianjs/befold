import Foundation

/// 比較のために準備した 1 列。
///
/// 型は値のある行の半数以上が数・日時として読めるかで決める。全行を条件にすると、`N/A` が
/// 1 つあるだけで `10` が `9` より前に来る。読めない値は並び順の後ろへ、空の値は最後へ置く
/// (昇順・降順とも)。
struct CsvColumn {
    enum Kind: Equatable {
        case text
        case number
        case date(CsvDateParser.Order)
    }

    let kind: Kind
    /// 数・日時の列での値。読めない行は NaN。文字の列では空。
    private let keys: [Double]
    private let texts: CsvFoldedTexts

    init(table: CsvTable, index: Int, preferredOrder: CsvDateParser.Order = .current) {
        var texts = CsvFoldedTexts()
        var numbers: [Double] = []
        numbers.reserveCapacity(table.rowCount)
        var filled = 0
        var numeric = 0
        table.forEachCell(in: index) { cell in
            texts.append(cell)
            let value = CsvNumberParser.parse(cell.trimmed)
            numbers.append(value ?? .nan)
            if value != nil { numeric += 1 }
            if !cell.trimmed.isEmpty { filled += 1 }
        }
        self.texts = texts
        if filled > 0, numeric * 2 >= filled {
            kind = .number
            keys = numbers
        } else if let (order, dates) = Self.dates(in: table, index, filled: filled, preferred: preferredOrder) {
            kind = .date(order)
            keys = dates
        } else {
            kind = .text
            keys = []
        }
    }

    /// 日時として読めた数が多い並びを採る。`13/04/2026` があれば日が先だと分かる。
    private static func dates(
        in table: CsvTable, _ index: Int, filled: Int, preferred: CsvDateParser.Order
    ) -> (CsvDateParser.Order, [Double])? {
        guard filled > 0 else { return nil }
        func read(_ order: CsvDateParser.Order) -> (order: CsvDateParser.Order, keys: [Double], count: Int) {
            var keys: [Double] = []
            keys.reserveCapacity(table.rowCount)
            var count = 0
            table.forEachCell(in: index) { cell in
                let date = CsvDateParser.parse(cell.trimmed, order: order)
                keys.append(date?.seconds ?? .nan)
                if date != nil { count += 1 }
            }
            return (order, keys, count)
        }
        var best = read(preferred)
        // 1 つも読めない列(ふつうの文字の列)で、もう一方の並びまで試さない。
        guard best.count > 0 else { return nil }
        if best.count < filled {
            let other = read(preferred.opposite)
            if other.count > best.count { best = other }
        }
        return best.count * 2 >= filled ? (best.order, best.keys) : nil
    }

    // MARK: - 並べ替え

    /// 同じ値の行は元の順のまま並べる。
    func sorted(_ rows: [Int], descending: Bool) -> [Int] {
        guard kind != .text else { return sortedByText(rows, descending: descending) }
        let wanted: ComparisonResult = descending ? .orderedDescending : .orderedAscending
        var keyed: [(key: Double, row: Int)] = []
        var rest: [Int] = []
        for row in rows {
            if keys[row].isNaN {
                rest.append(row)
            } else {
                keyed.append((keys[row], row))
            }
        }
        keyed.sort { left, right in
            if left.key != right.key { return descending ? left.key > right.key : left.key < right.key }
            guard left.key.magnitude >= Self.inexactFrom else { return left.row < right.row }
            let result = compareInexact(left.row, right.row, isNegative: left.key < 0)
            return result == .orderedSame ? left.row < right.row : result == wanted
        }
        return keyed.map(\.row) + sortedByText(rest, descending: descending)
    }

    /// これ以上の整数は Double では隣の値と区別できない。長い ID を取り違えないよう、文字で比べ直す。
    private static let inexactFrom = 9_007_199_254_740_992.0

    private func compareInexact(_ left: Int, _ right: Int, isNegative: Bool) -> ComparisonResult {
        isNegative ? texts.compare(right, left) : texts.compare(left, right)
    }

    private func sortedByText(_ rows: [Int], descending: Bool) -> [Int] {
        let filled = rows.filter { !texts.isBlank($0) }
        return texts.sorted(filled, descending: descending) + rows.filter { texts.isBlank($0) }
    }

    // MARK: - 絞り込み

    func predicate(for filter: CsvTableQuery.Filter) -> (Int) -> Bool {
        let value = CsvFoldedTexts.folded(filter.value)
        switch filter.condition {
        case .blank: return { texts.isBlank($0) }
        case .notBlank: return { !texts.isBlank($0) }
        case .contains: return { texts.contains(value, at: $0) }
        case .notContains: return { !texts.contains(value, at: $0) }
        case .equals: return comparison(with: filter.value) { $0 == .orderedSame }
        case .notEquals:
            let equals = comparison(with: filter.value) { $0 == .orderedSame }
            return { !equals($0) }
        case .greater: return comparison(with: filter.value) { $0 == .orderedDescending }
        case .greaterOrEqual: return comparison(with: filter.value) { $0 != .orderedAscending }
        case .less: return comparison(with: filter.value) { $0 == .orderedAscending }
        case .lessOrEqual: return comparison(with: filter.value) { $0 != .orderedDescending }
        }
    }

    /// 値を列の型で読めればその型で、読めなければ文字として比べる。
    private func comparison(
        with value: String, _ accepts: @escaping (ComparisonResult) -> Bool
    ) -> (Int) -> Bool {
        let folded = CsvFoldedTexts.folded(value)
        if let range = range(of: value) {
            let isInexact = range.lowerBound.magnitude >= Self.inexactFrom
            return { row in
                let key = keys[row]
                guard !key.isNaN else { return false }
                if key < range.lowerBound { return accepts(.orderedAscending) }
                if key > range.upperBound { return accepts(.orderedDescending) }
                guard isInexact else { return accepts(.orderedSame) }
                return accepts(texts.compare(row, with: folded))
            }
        }
        return { row in !texts.isBlank(row) && accepts(texts.compare(row, with: folded)) }
    }

    /// 時刻の無い日付は、その日全体として扱う(`2026-12-21` は 15 時の行にも一致する)。
    private func range(of value: String) -> ClosedRange<Double>? {
        var value = value
        return value.withUTF8 { buffer in
            switch kind {
            case .text: nil
            case .number: CsvNumberParser.parse(buffer.trimmed).map { $0 ... $0 }
            case let .date(order):
                CsvDateParser.parse(buffer.trimmed, order: order).map {
                    $0.seconds ... ($0.hasTime ? $0.seconds : ($0.seconds + 86400).nextDown)
                }
            }
        }
    }
}

extension UnsafeBufferPointer<UInt8> {
    /// 前後の空白と制御文字を除いた範囲。
    var trimmed: Self {
        var start = 0
        var end = count
        while start < end, self[start] <= 0x20 {
            start += 1
        }
        while end > start, self[end - 1] <= 0x20 {
            end -= 1
        }
        return Self(rebasing: self[start ..< end])
    }
}
