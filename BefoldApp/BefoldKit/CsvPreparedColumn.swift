import Foundation

/// 照会した列だけを保持する。配列の添字は常に見出しも含む元レコード番号。
/// 型判定と数値キーは列全体から作り、現在のフィルター結果には依存しない。
struct CsvPreparedColumn: Sendable {
    let values: [String]
    let type: CsvColumnType
    let decimals: [CsvDecimalKey?]
    /// 保持予算用の保守的な概算。実プロセスの RSS を表す値ではない。
    let estimatedByteCount: Int

    init(storage: CsvColumnValues, firstDataRow: Int, maximumEstimatedBytes: Int) throws {
        values = storage.values
        var budget = CsvColumnValues.Budget(limit: maximumEstimatedBytes)
        try budget.add(storage.estimatedByteCount)
        var keys: [CsvDecimalKey?] = []
        var isDecimal = true
        var hasNumber = false
        for index in values.indices {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard isDecimal else { continue }
            try Self.ensureKeySlot(in: &keys, maximumCount: values.count, budget: &budget)
            guard index >= firstDataRow else {
                keys.append(nil)
                continue
            }
            let trimmed = values[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                keys.append(nil)
                continue
            }
            // 数字列の割り当てに入る前に最大格納量を確認し、完成後は実際の概算を計上する。
            try budget.check(trimmed.utf8.count + CsvColumnValues.stringOverhead)
            guard let key = CsvDecimalKey(trimmed), !CsvDecimalKey.hasLeadingZeros(trimmed) else {
                isDecimal = false
                keys.removeAll(keepingCapacity: false)
                budget.remove(budget.used - storage.estimatedByteCount)
                continue
            }
            try budget.add(key.estimatedByteCount - MemoryLayout<CsvDecimalKey>.stride)
            hasNumber = true
            keys.append(key)
        }
        type = isDecimal && hasNumber ? .decimal : .text
        decimals = type == .decimal ? keys : []
        estimatedByteCount = type == .decimal ? budget.used : storage.estimatedByteCount
        try Task.checkCancellation()
    }

    private static func ensureKeySlot(
        in keys: inout [CsvDecimalKey?], maximumCount: Int, budget: inout CsvColumnValues.Budget
    ) throws {
        guard keys.count == keys.capacity else { return }
        let target = min(maximumCount, max(1, keys.capacity * 2))
        let previous = keys.capacity
        let stride = MemoryLayout<CsvDecimalKey?>.stride
        // 一件ずつの reserve はせず、幾何級数で増やす。確保する前に予算を消費する。
        try budget.add((target - previous) * stride)
        keys.reserveCapacity(target)
        try budget.add((keys.capacity - target) * stride)
    }

    /// 同値の tie-break はソート方向に影響されない元レコード番号。
    func precedes(_ lhs: Int, _ rhs: Int, direction: CsvSortDirection) -> Bool {
        if type == .decimal {
            return decimalPrecedes(lhs, rhs, direction: direction)
        }
        let left = values[lhs]
        let right = values[rhs]
        if left.isEmpty != right.isEmpty { return !left.isEmpty }
        if left == right { return lhs < rhs }
        return direction == .ascending ? left < right : right < left
    }

    private func decimalPrecedes(_ lhs: Int, _ rhs: Int, direction: CsvSortDirection) -> Bool {
        switch (decimals[lhs], decimals[rhs]) {
        case let (left?, right?):
            if left == right { return lhs < rhs }
            return direction == .ascending ? left < right : right < left
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return lhs < rhs
        }
    }
}
