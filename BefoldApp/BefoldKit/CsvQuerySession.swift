import Foundation

/// ビューアごとのクエリ寿命を管理する。新しい要求は以前の要求を取り消す。
/// DOM や表示モードは持たず、結果の documentID/queryID を UI へ返す。
public actor CsvQuerySession {
    private var engine: CsvQueryEngine
    private let cacheByteLimit: Int
    private var documentID: UUID
    private var latestQueryID: UUID?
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
                latestQueryID = result.queryID
                return result
            } catch {
                if revision == requestRevision { pending = nil }
                throw error
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// 現在の結果だけを actor 上でページ化する。新クエリや文書切替後の古いページ要求は拒否する。
    public func page(_ result: CsvQueryResult, offset: Int, limit: Int) throws -> CsvQueryPage {
        try Task.checkCancellation()
        guard result.documentID == documentID, result.queryID == latestQueryID else {
            throw CsvQueryError.staleResult
        }
        return try result.page(offset: offset, limit: limit)
    }

    /// 表示終了などで現在の要求を無効化する。完成済みの列キャッシュは再利用できる。
    public func cancel() {
        revision &+= 1
        latestQueryID = nil
        pending?.cancel()
        pending = nil
    }

    /// ファイル変更時は別のスナップショットへ切り替え、古い要求とキャッシュを破棄する。
    public func replaceDocument(_ document: CsvDocument) {
        cancel()
        documentID = document.documentID
        engine = CsvQueryEngine(document: document, cacheByteLimit: cacheByteLimit)
    }

    deinit {
        pending?.cancel()
    }
}
