/// ソースサイズだけでは制限できない、極端な行数・列数とページ展開量の上限。
/// 上限超過は明示的なエラーにし、ファイルの一部だけを照会した結果を返さない。
public enum CsvQueryLimits: Sendable {
    public static let maxFieldBytes = 1024 * 1024
    public static let maxRecords = 5_000_000
    public static let maxColumns = 16384
    public static let maxPageCells = 100_000
    public static let maxPageUTF8Bytes = 4 * 1024 * 1024
    /// 一列を処理する作業量の概算。列は順に解放し、保持キャッシュの上限とは独立して適用する。
    public static let maxWorkingColumnBytes = 256 * 1024 * 1024
}
