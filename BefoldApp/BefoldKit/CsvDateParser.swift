import Foundation

/// CSV によくある日付と日時の書き方を読む。`2026-12-21T15:04:05Z` / `2026/12/21 15:04` /
/// `2026年12月21日` / `12/21/2026 3:04 PM` / `21.12.2026` / `Dec 21, 2026` / `21-Dec-2026`。
/// 時差の書かれていない日時は、すべて同じ時間帯のものとして比べる。
enum CsvDateParser {
    /// `4/5/2026` のような書き方で、月と日のどちらが先か。
    enum Order {
        case monthFirst
        case dayFirst

        var opposite: Order {
            self == .monthFirst ? .dayFirst : .monthFirst
        }

        /// 使っている地域の並び。
        static var current: Order {
            let format = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: .current) ?? "M/d"
            guard let month = format.firstIndex(of: "M"),
                  let day = format.firstIndex(of: "d") else { return .monthFirst }
            return month < day ? .monthFirst : .dayFirst
        }
    }

    struct Value {
        let seconds: Double
        let hasTime: Bool
    }

    static func parse(_ text: UnsafeBufferPointer<UInt8>, order: Order) -> Value? {
        // 最も短い書き方は 1/2/26。長い文章は読まずに外す。
        guard (6 ... 40).contains(text.count) else { return nil }
        var cursor = Cursor(text: text)
        guard let days = days(&cursor, order) else { return nil }
        guard !cursor.isAtEnd else { return Value(seconds: Double(days) * 86400, hasTime: false) }
        guard cursor.skip(0x54) || cursor.skipSpaces(), let time = seconds(&cursor), cursor.isAtEnd else { return nil }
        return Value(seconds: Double(days) * 86400 + time, hasTime: true)
    }

    // MARK: - 日付

    private static func days(_ cursor: inout Cursor, _ order: Order) -> Int? {
        if let month = cursor.monthName() { return monthNameFirst(month, &cursor) }
        guard let first = cursor.numberWithWidth(1 ... 4), first.width != 3 else { return nil }
        if first.width == 4 { return yearFirst(first.value, &cursor) }
        guard let separator = cursor.next() else { return nil }
        if let month = cursor.monthName() {
            guard cursor.skip(separator), let year = cursor.year() else { return nil }
            return days(year, month, first.value)
        }
        guard [0x2F, 0x2D, 0x2E].contains(separator), let second = cursor.number(1 ... 2),
              cursor.skip(separator), let year = cursor.year() else { return nil }
        // ピリオド区切りは日が先の地域の書き方。
        return order == .dayFirst || separator == 0x2E
            ? days(year, second, first.value) : days(year, first.value, second)
    }

    private static func monthNameFirst(_ month: Int, _ cursor: inout Cursor) -> Int? {
        cursor.skipSpaces()
        guard let day = cursor.number(1 ... 2) else { return nil }
        _ = cursor.skip(0x2C)
        guard cursor.skipSpaces(), let year = cursor.number(4 ... 4) else { return nil }
        return days(year, month, day)
    }

    private static func yearFirst(_ year: Int, _ cursor: inout Cursor) -> Int? {
        if cursor.skip("年") {
            guard let month = cursor.number(1 ... 2), cursor.skip("月"),
                  let day = cursor.number(1 ... 2), cursor.skip("日") else { return nil }
            return days(year, month, day)
        }
        guard let separator = cursor.next(), [0x2F, 0x2D, 0x2E].contains(separator),
              let month = cursor.number(1 ... 2), cursor.skip(separator),
              let day = cursor.number(1 ... 2) else { return nil }
        return days(year, month, day)
    }

    /// 1970-01-01 からの日数。3 月を年の始まりとみなすと、うるう日が年末に来て場合分けが要らない。
    private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int? {
        let isLeap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let lengths = (31, isLeap ? 29 : 28)
        guard (1 ... 12).contains(month) else { return nil }
        let length = month == 2 ? lengths.1 : [4, 6, 9, 11].contains(month) ? 30 : lengths.0
        guard (1 ... length).contains(day) else { return nil }
        let shifted = month > 2 ? year : year - 1
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        return shifted * 365 + shifted / 4 - shifted / 100 + shifted / 400 + dayOfYear - 719_468
    }

    // MARK: - 時刻

    private static func seconds(_ cursor: inout Cursor) -> Double? {
        guard var hour = cursor.number(1 ... 2), cursor.skip(0x3A), let minute = cursor.number(2 ... 2),
              hour < 24, minute < 60 else { return nil }
        var second = 0.0
        if cursor.skip(0x3A) {
            guard let whole = cursor.number(2 ... 2), whole <= 60 else { return nil }
            second = Double(whole)
            if cursor.skip(0x2E) || cursor.skip(0x2C) {
                guard let fraction = cursor.numberWithWidth(1 ... 9) else { return nil }
                second += Double(fraction.value) / pow(10, Double(fraction.width))
            }
        }
        cursor.skipSpaces()
        if let isAfternoon = cursor.meridiem() {
            guard (1 ... 12).contains(hour) else { return nil }
            hour = hour % 12 + (isAfternoon ? 12 : 0)
            cursor.skipSpaces()
        }
        guard let offset = zoneOffset(&cursor) else { return nil }
        return Double(hour * 3600 + minute * 60 - offset) + second
    }

    private static func zoneOffset(_ cursor: inout Cursor) -> Int? {
        if cursor.isAtEnd || cursor.skip("Z") || cursor.skip("UTC") || cursor.skip("GMT") { return 0 }
        guard let sign = cursor.next(), sign == 0x2B || sign == 0x2D,
              let hour = cursor.number(2 ... 2) else { return nil }
        _ = cursor.skip(0x3A)
        let minute = cursor.isAtEnd ? 0 : cursor.number(2 ... 2)
        guard let minute, hour <= 14, minute < 60 else { return nil }
        return (sign == 0x2D ? -1 : 1) * (hour * 3600 + minute * 60)
    }

    // MARK: - 読み取り位置

    private struct Cursor {
        let text: UnsafeBufferPointer<UInt8>
        var index = 0

        private static let months: [[UInt8]] = [
            "january", "february", "march", "april", "may", "june",
            "july", "august", "september", "october", "november", "december",
        ].map { Array($0.utf8) }

        var isAtEnd: Bool {
            index == text.count
        }

        mutating func next() -> UInt8? {
            guard !isAtEnd else { return nil }
            index += 1
            return text[index - 1]
        }

        mutating func skip(_ byte: UInt8) -> Bool {
            guard !isAtEnd, text[index] == byte else { return false }
            index += 1
            return true
        }

        mutating func skip(_ word: String) -> Bool {
            guard text[index...].starts(with: word.utf8) else { return false }
            index += word.utf8.count
            return true
        }

        /// 1 つ以上の空白を飛ばしたら true。
        @discardableResult
        mutating func skipSpaces() -> Bool {
            let start = index
            while skip(0x20) {}
            return index > start
        }

        mutating func numberWithWidth(_ widths: ClosedRange<Int>) -> (value: Int, width: Int)? {
            let start = index
            var value = 0
            while !isAtEnd, (0x30 ... 0x39).contains(text[index]) {
                guard index - start < widths.upperBound else { return nil }
                value = value * 10 + Int(text[index] - 0x30)
                index += 1
            }
            return index - start >= widths.lowerBound ? (value, index - start) : nil
        }

        mutating func number(_ widths: ClosedRange<Int>) -> Int? {
            numberWithWidth(widths)?.value
        }

        /// 2 桁の年は 1970〜2069 年として読む。
        mutating func year() -> Int? {
            guard let year = numberWithWidth(2 ... 4), year.width != 3 else { return nil }
            guard year.width == 2 else { return year.value }
            return year.value + (year.value < 70 ? 2000 : 1900)
        }

        /// 英語の月名(3 文字以上の略称でもよい)。
        mutating func monthName() -> Int? {
            var end = index
            while end < text.count, (0x61 ... 0x7A).contains(text[end] | 0x20) {
                end += 1
            }
            guard end - index >= 3 else { return nil }
            let word = text[index ..< end].map { $0 | 0x20 }
            guard let month = Self.months.firstIndex(where: { $0.starts(with: word) }) else { return nil }
            index = end
            return month + 1
        }

        /// AM なら false、PM なら true。
        mutating func meridiem() -> Bool? {
            guard index + 2 <= text.count, text[index + 1] | 0x20 == 0x6D else { return nil }
            let letter = text[index] | 0x20
            guard letter == 0x61 || letter == 0x70 else { return nil }
            index += 2
            return letter == 0x70
        }
    }
}
