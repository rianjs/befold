/// クエリの入力検証エラー。表示文言は呼び出し側がローカライズする。
public enum CsvQueryError: Error, Equatable, Sendable {
    case staleResult
    case resourceLimit(CsvResourceLimitReason)
    case invalidColumn
    case invalidRow
    case invalidPage
    case invalidNumber
    case nonNumericColumn
}
