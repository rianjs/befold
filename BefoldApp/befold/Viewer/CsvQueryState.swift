import BefoldKit

/// 窓が表示中の CSV/TSV に当てる並べ替えと絞り込み。
struct CsvQueryState {
    var query = CsvTableQuery()
    /// ソース表示中か。
    var isSourceShown = false

    /// 読み込みに当てるクエリ。
    var effective: CsvTableQuery {
        isSourceShown ? CsvTableQuery() : query
    }
}
