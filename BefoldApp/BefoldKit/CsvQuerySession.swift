import Foundation

/// ビューアごとのクエリ寿命を管理する。新しい要求は以前の処理中の要求を取り消す。
/// 最後に成功した結果は、次の成功または文書切替までページ化できる。
/// DOM や表示モードは持たず、結果の documentID/queryID を UI へ返す。
public actor CsvQuerySession {
    private var engine: CsvQueryEngine
    private let cacheByteLimit: Int
    private var documentID: UUID
    private var appliedQueryID: UUID?
    private var revision: UInt64 = 0
    private var pending: Task<CsvQueryResult, Error>?
    private let beforePublish: (@Sendable (CsvQueryResult) async -> Void)?

    public init(document: CsvDocument, cacheByteLimit: Int = 64 * 1024 * 1024) {
        documentID = document.documentID
        self.cacheByteLimit = max(0, cacheByteLimit)
        engine = CsvQueryEngine(document: document, cacheByteLimit: max(0, cacheByteLimit))
        beforePublish = nil
    }

    /// await task.value の完了と actor への復帰の間には、実運用でも別要求が入りうる。
    /// 完了済みの worker を cancel しても結果は取り消せないため、その境界をゲートで
    /// 再現し世代確認を検証する internal の入口。公開 API はフックを持たない。
    init(
        document: CsvDocument, cacheByteLimit: Int = 64 * 1024 * 1024,
        beforePublish: (@Sendable (CsvQueryResult) async -> Void)?
    ) {
        documentID = document.documentID
        self.cacheByteLimit = max(0, cacheByteLimit)
        engine = CsvQueryEngine(document: document, cacheByteLimit: max(0, cacheByteLimit))
        self.beforePublish = beforePublish
    }

    /// ファイル全体を照会する。古い要求が後から完了しても結果として返さない。
    public func query(_ query: CsvQuery) async throws -> CsvQueryResult {
        try Task.checkCancellation()
        cancel()
        let requestRevision = revision
        let worker = engine
        let task = Task { try await worker.execute(query) }
        pending = task
        return try await withTaskCancellationHandler {
            do {
                let result = try await task.value
                if let beforePublish { await beforePublish(result) }
                try Task.checkCancellation()
                guard revision == requestRevision else { throw CancellationError() }
                pending = nil
                appliedQueryID = result.queryID
                return result
            } catch {
                if revision == requestRevision { pending = nil }
                throw error
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// 最後に成功した結果だけをページ化する。置換要求の実行中・失敗後も利用できる。
    /// 新しい結果の成功または文書切替後は、以前の結果へのページ要求を拒否する。
    public func page(_ result: CsvQueryResult, offset: Int, limit: Int) throws -> CsvQueryPage {
        try Task.checkCancellation()
        guard result.documentID == documentID, result.queryID == appliedQueryID else {
            throw CsvQueryError.staleResult
        }
        return try result.page(offset: offset, limit: limit)
    }

    /// 処理中の要求だけを無効化する。最後に成功した結果と列キャッシュは保持する。
    public func cancel() {
        revision &+= 1
        pending?.cancel()
        pending = nil
    }

    /// 処理中の要求・適用済み結果・列キャッシュを破棄し、文書を切り替える。
    /// 同じ CsvDocument 値を渡した場合も、以前の結果へのページ要求は無効になる。
    public func replaceDocument(_ document: CsvDocument) {
        cancel()
        appliedQueryID = nil
        documentID = document.documentID
        engine = CsvQueryEngine(document: document, cacheByteLimit: cacheByteLimit)
    }

    deinit {
        pending?.cancel()
    }
}
