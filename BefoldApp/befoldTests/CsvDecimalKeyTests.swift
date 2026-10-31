@testable import BefoldKit
import Testing

@Suite
struct CsvDecimalKeyTests {
    private func key(_ text: String) throws -> CsvDecimalKey {
        try #require(CsvDecimalKey(text))
    }

    @Test("ASCII 十進数以外と未除去の空白は受け付けない", arguments: [
        "", "+", "-", ".5", "1.", "1e3", "1E-3", "1/3", "1,000", "NaN", "Infinity",
        "１２", "١٢", "--1", "+-1", "1.2.3", " 1", "1 ", "\t1", "1\n",
    ])
    func rejectsInvalidGrammar(_ text: String) {
        #expect(CsvDecimalKey(text) == nil)
    }

    @Test("Double の整数精度を超えても隣接値と小数差を区別する")
    func distinguishesBeyondBinaryFloatingPointPrecision() throws {
        let lower = try key("9007199254740992")
        let between = try key("9007199254740992.0000000000000001")
        let upper = try key("9007199254740993")
        #expect(lower < between)
        #expect(between < upper)
        #expect(try key("-9007199254740993") < key("-9007199254740992"))
    }

    @Test("長い整数・小数にオーバーフローやアンダーフローがない")
    func preservesArbitraryDecimalPrecision() throws {
        let huge = try key(String(repeating: "9", count: 1000))
        let larger = try key("1" + String(repeating: "0", count: 1000))
        let tiny = try key("0." + String(repeating: "0", count: 1000) + "1")
        let bigger = try key("0." + String(repeating: "0", count: 999) + "1")
        #expect(huge < larger)
        #expect(try key("0") < tiny)
        #expect(tiny < bigger)
        let fractional = "1." + String(repeating: "0", count: 80)
        #expect(try key(fractional + "1") < key(fractional + "2"))
    }

    @Test("表記の違いと符号付きゼロは比較上の同値を保つ", arguments: [
        ("0", "-00.000"), ("1", "+001.000"), ("-2.5", "-02.5000"), ("0.001", "+000.00100"),
    ])
    func equivalentRepresentationsShareKey(_ pair: (String, String)) throws {
        let first = try key(pair.0)
        let second = try key(pair.1)
        #expect(first == second)
        #expect(!(first < second))
        #expect(!(second < first))
    }

    @Test("先頭ゼロの列型ポリシーを比較キーの等価性から分離する")
    func separatesLeadingZeroInference() throws {
        #expect(CsvDecimalKey.hasLeadingZeros("001"))
        #expect(CsvDecimalKey.hasLeadingZeros("-001.2"))
        #expect(CsvDecimalKey.hasLeadingZeros("+00"))
        #expect(!CsvDecimalKey.hasLeadingZeros("0"))
        #expect(!CsvDecimalKey.hasLeadingZeros("0.5"))
        #expect(!CsvDecimalKey.hasLeadingZeros("-0.5"))
        #expect(try key("001") == key("1"))
    }

    @Test("負数・ゼロ・小数を通じて比較の推移性と同値関係を保つ")
    func maintainsTotalOrder() throws {
        let values = ["-100", "-1.02", "-1.002", "-0", "0", "+00.0", "0.00001", "0.01", "1", "1.0", "1.001", "10"]
        let keys = try values.map { try key($0) }
        #expect(keys.sorted() == keys)
        for first in keys {
            #expect(!(first < first))
            for second in keys {
                #expect(!(first < second && second < first))
                #expect((first == second) == (!(first < second) && !(second < first)))
                for third in keys where first < second && second < third {
                    #expect(first < third)
                }
            }
        }
    }
}
