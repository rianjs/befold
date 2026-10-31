/// 資源上限の種類。UI はこの値から表示文言と復帰操作を選び、エラー文字列を解析しない。
/// 元ファイルのサイズ・文字コードの失敗は、既存の読み込みエラーが表す。
public enum CsvResourceLimitReason: Sendable, Equatable {
    /// 一列の値・正確な数値キーを準備する作業メモリの概算上限。
    case workingMemory
    /// 復号する一つの生フィールドのバイト上限。
    case fieldBytes
    /// 見出しを含む論理レコード数の上限。
    case recordCount
    /// 文書の列数上限。
    case columnCount
    /// 一つの検索入力の UTF-8 バイト上限。
    case queryLiteralBytes
    /// oneOf の検索入力全体の UTF-8 バイト上限。
    case queryValuesBytes
    /// 列名だけでページの UTF-8 バイト上限を超える。
    case pageMetadataBytes
    /// 列名と一行のセル値がページの UTF-8 バイト上限へ収まらない。
    case pageRowBytes
}
