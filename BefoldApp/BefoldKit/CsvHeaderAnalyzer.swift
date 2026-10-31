import Foundation

/// 見出し判定は完全な文書と指定モードだけから決める。絞り込み結果・表示ページは受け取らない。
/// 自動判定で確信できない先頭レコードはデータとして残し、明示指定で補えるようにする。
enum CsvHeaderAnalyzer: Sendable {
    private static let sampleLimit = 200
    private static let minimumSamples = 3
    private static let minimumContrasts = 2

    static func resolve(document: CsvDocument, mode: CsvHeaderMode) throws -> CsvHeaderDecision {
        try Task.checkCancellation()
        guard document.recordCount > 0 else {
            return CsvHeaderDecision(requestedMode: mode, hasHeader: false, reason: .empty)
        }
        switch mode {
        case .firstRow:
            return CsvHeaderDecision(requestedMode: mode, hasHeader: true, reason: .explicit)
        case .none:
            return CsvHeaderDecision(requestedMode: mode, hasHeader: false, reason: .explicit)
        case .automatic:
            let hasHeader = try hasTypedContrast(document)
            let reason: CsvHeaderReason = hasHeader ? .typedContrast : .ambiguous
            return CsvHeaderDecision(requestedMode: mode, hasHeader: hasHeader, reason: reason)
        }
    }

    /// 先頭を含む最大 200 レコードを使う保守的な規則。
    /// - 実際の列数が揃い、先頭は空でなく重複のない短い文字ラベルである。
    /// - 少なくとも 2 列で、後続の非空値が同じ型を保ち、各列に 3 件以上ある。
    /// 型は対照の証拠だけであり、並べ替え用の列型をここで確定しない。
    private static func hasTypedContrast(_ document: CsvDocument) throws -> Bool {
        guard document.recordCount > minimumSamples else { return false }
        let width = try document.fieldCount(at: 0)
        guard width >= minimumContrasts else { return false }
        let first = try document.row(at: 0).prefix(width)
        let labels = first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard labels.allSatisfy(isLabel) else { return false }
        guard Set(labels.map { $0.lowercased() }).count == labels.count else { return false }

        var evidence = Array(repeating: ColumnEvidence(), count: width)
        for rowIndex in 1 ..< min(document.recordCount, sampleLimit) {
            try Task.checkCancellation()
            guard try document.fieldCount(at: rowIndex) == width else { return false }
            let row = try document.row(at: rowIndex)
            for column in 0 ..< width {
                evidence[column].observe(row[column])
            }
        }
        return evidence.count(where: { !$0.rejected && $0.count >= minimumSamples }) >= minimumContrasts
    }

    private static func isLabel(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 128, valueKind(value) == nil else { return false }
        let scalars = value.unicodeScalars
        guard !scalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        return scalars.contains(where: CharacterSet.letters.contains)
    }

    private enum ValueKind: Sendable {
        case decimal
        case boolean
        case isoShape
    }

    /// ISO は日付の形の証拠に限る。日時への変換や暦としての正当性の保証はしない。
    /// 時刻付きはタイムゾーン必須で、曖昧な地域別日付や小数・指数には広げない。
    private static let isoPattern =
        #"^[0-9]{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])"#
            + #"(?:T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]"#
            + #"(?:\.[0-9]+)?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9]))?$"#

    private static func valueKind(_ value: String) -> ValueKind? {
        if CsvDecimalKey(value) != nil { return .decimal }
        let lower = value.lowercased()
        if lower == "true" || lower == "false" { return .boolean }
        guard (10 ... 64).contains(value.utf8.count) else { return nil }
        return value.range(of: isoPattern, options: .regularExpression) == nil ? nil : .isoShape
    }

    private struct ColumnEvidence {
        var kind: ValueKind?
        var count = 0
        var rejected = false

        mutating func observe(_ cell: String) {
            guard !rejected else { return }
            let value = cell.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            guard let observed = CsvHeaderAnalyzer.valueKind(value) else {
                rejected = true
                return
            }
            guard kind == nil || kind == observed else {
                rejected = true
                return
            }
            kind = observed
            count += 1
        }
    }
}
