// 全件照会の負荷を UI 描画から分離して測る。通常の CI に時間閾値は設けない。
// swiftc -parse-as-library -O scripts/benchmark-csv-query.swift \
//   BefoldApp/BefoldKit/Csv*.swift BefoldApp/BefoldKit/NormalizedTextCache.swift \
//   BefoldApp/BefoldKit/TextEncoding.swift BefoldApp/BefoldKit/BlockingWork.swift -o BENCHMARK
import CryptoKit
import Darwin
import Foundation

@main
struct CsvQueryBenchmark {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if let mode = arguments.first, mode.hasPrefix("--dump-") {
                try await dump(arguments)
            } else if arguments.first == "--sparse" {
                try await sparseBenchmark(arguments)
            } else {
                try await benchmark(arguments)
            }
        } catch {
            emit(["error": String(describing: error)])
            exit(1)
        }
    }

    private static func dump(_ arguments: [String]) async throws {
        guard arguments.count == 2 else { throw UsageError.invalidArguments }
        let url = URL(fileURLWithPath: arguments[1])
        let delimiter: CsvDelimiter = url.pathExtension == "tsv" ? .tab : .comma
        let document: CsvDocument
        switch arguments[0] {
        case "--dump-raw":
            document = try CsvDocument(normalizedBytes: Array(Data(contentsOf: url)), delimiter: delimiter)
        case "--dump-normalized":
            document = try await CsvDocument.load(contentsOf: url, delimiter: delimiter)
        default:
            throw UsageError.invalidArguments
        }
        var rows: [[String]] = []
        for ordinal in 0 ..< document.recordCount {
            let row = try document.row(at: ordinal)
            try rows.append(Array(row.prefix(document.fieldCount(at: ordinal))))
        }
        emit(["recordCount": document.recordCount, "columnCount": document.columnCount, "rows": rows])
    }

    private static func sparseBenchmark(_ arguments: [String]) async throws {
        let positional = arguments.filter { !$0.hasPrefix("--") }
        guard positional.count == 1 else { throw UsageError.invalidArguments }
        let cacheMiB = try cacheMiB(arguments)
        let url = URL(fileURLWithPath: positional[0])
        let fingerprint = try fingerprint(url)
        let loadStarted = now()
        let document = try await CsvDocument.load(contentsOf: url, delimiter: .comma)
        let loadMs = now() - loadStarted
        guard document.columnCount > 1 else { throw UsageError.invalidArguments }
        let session = CsvQuerySession(document: document, cacheByteLimit: cacheMiB * 1024 * 1024)
        let filters = (1 ..< document.columnCount).map { CsvFilter.isEmpty(column: $0) }
        var output: [String: Any] = [
            "mode": "sparse", "file": url.lastPathComponent, "input": fingerprint,
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "cacheByteLimit": cacheMiB * 1024 * 1024, "recordsIncludingHeader": document.recordCount,
            "columnCount": document.columnCount, "filterCount": filters.count,
            "loadMs": loadMs, "loadRSSMiB": residentMiB(),
            "measurement": "one native isEmpty query over every column after column zero; no WebKit or bridge",
        ]
        let started = now()
        do {
            let result = try await session.query(CsvQuery(headerMode: .firstRow, filters: filters))
            output["queryMs"] = now() - started
            output["outcome"] = "success"
            output["totalDataRows"] = result.totalDataRows
            output["totalMatches"] = result.totalMatches
            output["allDataRowsMatched"] = result.totalMatches == document.recordCount - 1
            output["firstSourceRecords"] = try result.page(offset: 0, limit: 3).rows.map(\.sourceRecord)
            if result.totalMatches > 0 {
                output["lastSourceRecord"] = try result.page(offset: result.totalMatches - 1, limit: 1)
                    .rows.first?.sourceRecord
            }
        } catch {
            output["queryMs"] = now() - started
            output["outcome"] = "error"
            output["error"] = String(describing: error)
            output["finalRSSMiB"] = residentMiB()
            output["peakRSSMiB"] = peakMiB()
            emit(output)
            exit(1)
        }
        output["finalRSSMiB"] = residentMiB()
        output["peakRSSMiB"] = peakMiB()
        emit(output)
    }

    private static func benchmark(_ arguments: [String]) async throws {
        let positional = arguments.filter { !$0.hasPrefix("--") }
        guard (5 ... 6).contains(positional.count),
              let numericColumn = Int(positional[1]), let textColumn = Int(positional[2])
        else { throw UsageError.invalidArguments }
        let headerMode = try header(positional.count == 6 ? positional[5] : "automatic")
        let cacheMiB = try cacheMiB(arguments)
        let url = URL(fileURLWithPath: positional[0])
        let delimiter: CsvDelimiter = url.pathExtension == "tsv" ? .tab : .comma
        let fingerprint = try fingerprint(url)
        let loadStarted = now()
        let document = try await CsvDocument.load(contentsOf: url, delimiter: delimiter)
        let loadMs = now() - loadStarted
        let loadRSS = residentMiB()
        let session = CsvQuerySession(document: document, cacheByteLimit: cacheMiB * 1024 * 1024)
        let sortQuery = CsvQuery(headerMode: headerMode, sort: CsvSort(column: numericColumn, direction: .descending))
        let (sortResult, coldSortMs) = try await measuredQuery(session, sortQuery)
        let sortMs = try await repeatQuery(session, sortQuery)
        let textFilter = CsvFilter.equals(column: textColumn, value: positional[3])
        let comparison: CsvNumberComparison = arguments.contains("--strict") ? .greaterThan : .greaterThanOrEqual
        let numberFilter = CsvFilter.number(column: numericColumn, comparison: comparison, value: positional[4])
        let textQuery = CsvQuery(headerMode: headerMode, filters: [textFilter])
        let numericQuery = CsvQuery(headerMode: headerMode, filters: [numberFilter])
        let combinedQuery = CsvQuery(headerMode: headerMode, filters: [textFilter, numberFilter])
        let (textResult, coldTextMs) = try await measuredQuery(session, textQuery)
        let textMs = try await repeatQuery(session, textQuery)
        let (numericResult, coldNumericMs) = try await measuredQuery(session, numericQuery)
        let numericMs = try await repeatQuery(session, numericQuery)
        let (combinedResult, coldCombinedMs) = try await measuredQuery(session, combinedQuery)
        let combinedMs = try await repeatQuery(session, combinedQuery)
        let pageStarted = now()
        let page = try sortResult.page(offset: 0, limit: 100)
        let pageMs = now() - pageStarted
        let serializationStarted = now()
        let payload = try JSONSerialization.data(withJSONObject: [
            "documentID": page.documentID.uuidString, "queryID": page.queryID.uuidString,
            "totalMatches": page.totalMatches,
            "rows": page.rows.map { ["sourceRecord": $0.sourceRecord, "cells": $0.cells] },
        ])
        let serializeMs = now() - serializationStarted
        var result: [String: Any] = [
            "file": url.lastPathComponent, "input": fingerprint,
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "cacheByteLimit": cacheMiB * 1024 * 1024, "recordsIncludingHeader": document.recordCount,
            "columnCount": document.columnCount, "headerMode": positional.count == 6 ? positional[5] : "automatic",
            "hasHeader": sortResult.header.hasHeader, "headerReason": String(describing: sortResult.header.reason),
            "dataRows": sortResult.totalDataRows, "loadMs": loadMs, "loadRSSMiB": loadRSS,
            "coldSortMs": coldSortMs, "repeatedSortMs": sortMs,
            "coldTextFilterMs": coldTextMs, "repeatedTextFilterMs": textMs, "textMatches": textResult.totalMatches,
            "coldNumericFilterMs": coldNumericMs, "repeatedNumericFilterMs": numericMs,
            "numericMatches": numericResult.totalMatches,
            "coldCombinedFilterMs": coldCombinedMs, "repeatedCombinedFilterMs": combinedMs,
            "combinedMatches": combinedResult.totalMatches,
            "pageMs": pageMs, "pageSerializeMs": serializeMs, "pageBytes": payload.count,
            "finalRSSMiB": residentMiB(), "peakRSSMiB": peakMiB(),
            "numericColumn": numericColumn, "textColumn": textColumn,
            "numericCutoff": positional[4], "numericComparison": arguments.contains("--strict") ? ">" : ">=",
            "firstSortedSourceRecords": page.rows.prefix(3).map(\.sourceRecord),
            "firstSortedNumericValues": page.rows.prefix(3).map { $0.cells[numericColumn] },
            "measurement": "production native load/query/page only; no WebKit or bridge; repeated queries may exceed cache budget",
        ]
        if textResult.totalMatches > 0 {
            result["lastTextMatchSourceRecord"] = try textResult.page(offset: textResult.totalMatches - 1, limit: 1)
                .rows.first?.sourceRecord
        }
        emit(result)
    }

    private static func cacheMiB(_ arguments: [String]) throws -> Int {
        let value = arguments.first { $0.hasPrefix("--cache-mib=") }
            .flatMap { Int($0.dropFirst("--cache-mib=".count)) } ?? 64
        guard (0 ... 1024).contains(value) else { throw UsageError.invalidArguments }
        return value
    }

    private static func measuredQuery(
        _ session: CsvQuerySession,
        _ query: CsvQuery
    ) async throws -> (CsvQueryResult, Double) {
        let started = now()
        let result = try await session.query(query)
        return (result, now() - started)
    }

    private static func repeatQuery(_ session: CsvQuerySession, _ query: CsvQuery) async throws -> [Double] {
        var samples: [Double] = []
        for _ in 0 ..< 3 {
            let (_, elapsed) = try await measuredQuery(session, query)
            samples.append(elapsed)
        }
        return samples
    }

    private static func header(_ value: String) throws -> CsvHeaderMode {
        switch value {
        case "automatic": return .automatic
        case "firstRow": return .firstRow
        case "none": return .none
        default: throw UsageError.invalidArguments
        }
    }

    private static func fingerprint(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return ["bytes": data.count, "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()]
    }

    private static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
    }

    private static func residentMiB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
    }

    private static func peakMiB() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576
    }

    private static func emit(_ value: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        FileHandle.standardOutput.write(data + Data([10]))
    }

    private enum UsageError: Error, Sendable, CustomStringConvertible {
        case invalidArguments
        var description: String {
            "Usage: benchmark-csv-query FILE NUMERIC_COLUMN TEXT_COLUMN TEXT_VALUE CUTOFF "
                + "[automatic|firstRow|none] [--strict] [--cache-mib=N]; or --dump-raw|--dump-normalized FILE; "
                + "or --sparse FILE [--cache-mib=N]"
        }
    }
}
