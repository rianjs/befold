/// 先頭の論理レコードを見出しとして扱う方針。
public enum CsvHeaderMode: Sendable {
    case automatic
    case firstRow
    case none
}

/// 見出しの有無を決めた根拠。曖昧な推測と空ファイルを区別する。
public enum CsvHeaderReason: Sendable {
    case explicit
    case typedContrast
    case ambiguous
    case empty
}

/// フィルターに依存しない見出し判定。元のレコード自体は削除しない。
public struct CsvHeaderDecision: Sendable, Equatable {
    public let requestedMode: CsvHeaderMode
    public let hasHeader: Bool
    public let reason: CsvHeaderReason

    public init(requestedMode: CsvHeaderMode, hasHeader: Bool, reason: CsvHeaderReason) {
        self.requestedMode = requestedMode
        self.hasHeader = hasHeader
        self.reason = reason
    }
}
