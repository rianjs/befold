/// CSV/TSV の区切り。任意文字列による構文の曖昧さを持ち込まない。
public enum CsvDelimiter: UInt8, Sendable {
    case comma = 44
    case tab = 9
}
