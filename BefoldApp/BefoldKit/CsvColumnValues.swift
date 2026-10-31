/// 復号済みの列と、その配列・文字列格納に対する予算用の概算。
/// 復号時に数えた値をキー準備へ渡し、すでに確保した全値を先に計上する。
struct CsvColumnValues: Sendable {
    static let columnOverhead = 128
    static let stringOverhead = 32

    let values: [String]
    let estimatedByteCount: Int

    /// 配列予約・値の復号・数値キーの準備で同じ加算規則を使う。
    /// 呼び出し側が制限を超える割り当てを始める前に確認するため、check と add を分ける。
    struct Budget {
        private let limit: Int
        private(set) var used = 0

        init(limit: Int) {
            self.limit = max(0, limit)
        }

        func check(_ bytes: Int) throws {
            guard bytes >= 0, bytes <= limit - used else { throw CsvQueryError.resourceLimit(.workingMemory) }
        }

        mutating func add(_ bytes: Int) throws {
            try check(bytes)
            used += bytes
        }

        mutating func remove(_ bytes: Int) {
            precondition(bytes >= 0 && bytes <= used)
            used -= bytes
        }
    }
}
