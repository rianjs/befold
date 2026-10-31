import Foundation

/// 全件クエリの一部を描画するためのページ。見出しは rows に含めない。
public struct CsvQueryPage: Sendable {
    public let queryID: UUID
    public let documentID: UUID
    public let header: CsvHeaderDecision
    public let columns: [CsvColumn]
    public let totalDataRows: Int
    public let totalMatches: Int
    public let offset: Int
    public let nextOffset: Int?
    public let rows: [CsvResultRow]
}

/// 元の論理レコード番号と表示用の値。sourceRecord は見出しも含むゼロ始まり。
public struct CsvResultRow: Sendable, Equatable {
    public let sourceRecord: Int
    public let cells: [String]
}

/// 列の識別子は index。重複した見出し名でも列を混同しない。
public struct CsvColumn: Sendable, Equatable {
    public let index: Int
    /// 元の見出し。見出しがない/空の場合は一始まりの列番号で補う。
    public let name: String
    public let type: CsvColumnType
}

/// unknown は未照会の列。型判定は照会する列だけを全件走査して確定する。
public enum CsvColumnType: Sendable {
    case unknown
    case text
    case decimal
}
