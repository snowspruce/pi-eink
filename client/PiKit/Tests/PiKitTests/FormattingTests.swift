import XCTest
@testable import PiKit

final class FormattingTests: XCTestCase {
    func testRunningBucketFloor() {
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(milliseconds: -1), 0)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(milliseconds: 0), 0)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(milliseconds: 4_999), 0)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(milliseconds: 5_000), 5_000)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(milliseconds: 9_999), 5_000)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(milliseconds: 12_345), 10_000)

        XCTAssertEqual(TimeFormatting.floorToRunningBucket(seconds: 0), 0)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(seconds: 4.9), 0)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(seconds: 5), 5)
        XCTAssertEqual(TimeFormatting.floorToRunningBucket(seconds: 12.3), 10)
    }

    func testElapsedFormatting() {
        XCTAssertEqual(TimeFormatting.elapsed(milliseconds: 0), "00:00")
        XCTAssertEqual(TimeFormatting.elapsed(milliseconds: 999), "00:00")
        XCTAssertEqual(TimeFormatting.elapsed(milliseconds: 1_000), "00:01")
        XCTAssertEqual(TimeFormatting.elapsed(milliseconds: 65_000), "01:05")
        XCTAssertEqual(TimeFormatting.elapsed(milliseconds: 3_600_000), "60:00")
        XCTAssertEqual(TimeFormatting.elapsed(milliseconds: -500), "00:00")
        XCTAssertEqual(TimeFormatting.elapsed(seconds: 65.4), "01:05")
        XCTAssertEqual(TimeFormatting.elapsed(seconds: .infinity), "00:00")
    }

    func testRunningElapsed() {
        XCTAssertEqual(TimeFormatting.runningElapsed(startMilliseconds: nil, nowMilliseconds: 100_000), 0)
        XCTAssertEqual(TimeFormatting.runningElapsed(startMilliseconds: 0, nowMilliseconds: 100_000), 0)
        XCTAssertEqual(TimeFormatting.runningElapsed(startMilliseconds: 1_000, nowMilliseconds: 6_999), 5_000)
        XCTAssertEqual(TimeFormatting.runningElapsed(startMilliseconds: 1_000, nowMilliseconds: 7_000), 5_000)
        XCTAssertEqual(TimeFormatting.runningElapsed(startMilliseconds: 5_000, nowMilliseconds: 4_000), 0)
    }

    func testMessageTimestampTodayOlderAndPreviousYear() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 15, minute: 0))!
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 9, minute: 5))!
        let older = cal.date(from: DateComponents(year: 2026, month: 1, day: 3, hour: 22, minute: 30))!
        let prev = cal.date(from: DateComponents(year: 2025, month: 11, day: 9, hour: 7, minute: 8))!
        func ms(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }
        XCTAssertEqual(TimeFormatting.messageTimestamp(milliseconds: ms(today), now: now, calendar: cal), "09:05")
        XCTAssertEqual(TimeFormatting.messageTimestamp(milliseconds: ms(older), now: now, calendar: cal), "01-03 22:30")
        XCTAssertEqual(TimeFormatting.messageTimestamp(milliseconds: ms(prev), now: now, calendar: cal), "2025-11-09 07:08")
        XCTAssertEqual(TimeFormatting.messageTimestamp(milliseconds: nil, now: now, calendar: cal), "")
        XCTAssertEqual(TimeFormatting.messageTimestamp(milliseconds: 0, now: now, calendar: cal), "")
    }

    func testUsageFormatting() {
        XCTAssertEqual(UsageFormatting.tokens(0), "")
        XCTAssertEqual(UsageFormatting.tokens(-10), "")
        XCTAssertEqual(UsageFormatting.tokens(850), "850t")
        XCTAssertEqual(UsageFormatting.tokens(1_000), "1.0kt")
        XCTAssertEqual(UsageFormatting.tokens(1_500), "1.5kt")
        XCTAssertEqual(UsageFormatting.tokens(12_000), "12kt")

        XCTAssertEqual(UsageFormatting.humanTokens(0), "0")
        XCTAssertEqual(UsageFormatting.humanTokens(999), "999")
        XCTAssertEqual(UsageFormatting.humanTokens(1_200), "1k")
        XCTAssertEqual(UsageFormatting.humanTokens(1_200_000), "1.2M")

        XCTAssertEqual(UsageFormatting.cost(0), "")
        XCTAssertEqual(UsageFormatting.cost(-1), "")
        XCTAssertEqual(UsageFormatting.cost(0.009), "$0.009")
        XCTAssertEqual(UsageFormatting.cost(0.05), "$0.05")
        XCTAssertEqual(UsageFormatting.cost(1.5), "$1.50")

        XCTAssertEqual(UsageFormatting.percent(0), "0%")
        XCTAssertEqual(UsageFormatting.percent(12.4), "12%")

        XCTAssertEqual(UsageFormatting.usage(Usage(input: 1_200, output: 300)), "↑1k ↓300")
        XCTAssertEqual(
            UsageFormatting.context(ContextUsage(tokens: 1_200, window: 100_000, percent: 12)),
            "1k/100k · 12%"
        )
    }

    func testTickBucket() {
        let bucket = Tick.bucket(Date(timeIntervalSinceReferenceDate: 12.7))
        XCTAssertEqual(bucket.timeIntervalSinceReferenceDate, 10, accuracy: 0.0001)
        let exact = Tick.bucket(Date(timeIntervalSinceReferenceDate: 15))
        XCTAssertEqual(exact.timeIntervalSinceReferenceDate, 15, accuracy: 0.0001)
    }

    func testTickStreamEmitsImmediatelyAndThenPeriodically() async {
        let stream = Tick.stream(interval: 0.01, emitImmediately: true)
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        let second = await iterator.next()
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        if let first, let second {
            XCTAssertLessThan(second.timeIntervalSince(first), 1.0)
        }
    }
}
