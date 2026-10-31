import Foundation

/// 完成済みの全件結果。後続のクエリやページ要求で順序・見出し・スナップショットは変わらない。
public struct CsvQueryResult: Sendable {
    public let queryID: UUID
    public var documentID: UUID {
        document.documentID
    }

    public let header: CsvHeaderDecision
    public let columns: [CsvColumn]
    public let totalDataRows: Int
    public var totalMatches: Int {
        rowIDs.count
    }

    /// セル全体は複製せず、元の不変文書とゼロ始まりのレコード番号だけを保持する。
    let document: CsvDocument
    let rowIDs: [Int]

    /// 上限付きページを元文書から復号する。範囲外は同じメタデータを持つ空ページを返す。
    /// バイト予算は列名とセル値の UTF-8 長で、JSON のエスケープや構造の分は含まない。
    public func page(offset: Int, limit: Int) throws -> CsvQueryPage {
        try Task.checkCancellation()
        guard offset >= 0, (1 ... 1000).contains(limit) else { throw CsvQueryError.invalidPage }
        // offset + limit は Int.max 付近でオーバーフローしうるため、残件数から計算する。
        let cellLimit = CsvQueryLimits.maxPageCells / max(1, document.columnCount)
        let count = offset < rowIDs.count ? min(limit, cellLimit, rowIDs.count - offset) : 0
        var rows: [CsvResultRow] = []
        rows.reserveCapacity(count)
        var byteCount = columns.reduce(0) { $0 + $1.name.utf8.count }
        guard byteCount <= CsvQueryLimits.maxPageUTF8Bytes else {
            throw CsvQueryError.resourceLimit(.pageMetadataBytes)
        }
        for index in 0 ..< count {
            try Task.checkCancellation()
            let sourceRecord = rowIDs[offset + index]
            let cells = try document.row(at: sourceRecord)
            let rowBytes = cells.reduce(0) { $0 + $1.utf8.count }
            if rowBytes > CsvQueryLimits.maxPageUTF8Bytes - byteCount {
                guard !rows.isEmpty else { throw CsvQueryError.resourceLimit(.pageRowBytes) }
                break
            }
            byteCount += rowBytes
            rows.append(CsvResultRow(sourceRecord: sourceRecord, cells: cells))
        }
        let end = rows.isEmpty ? offset : offset + rows.count
        try Task.checkCancellation()
        return CsvQueryPage(
            queryID: queryID, documentID: documentID, header: header, columns: columns,
            totalDataRows: totalDataRows, totalMatches: totalMatches, offset: offset,
            nextOffset: end < rowIDs.count ? end : nil, rows: rows
        )
    }
}
