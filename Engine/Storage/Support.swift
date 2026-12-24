import Foundation

/// Injectable "what time is it" so month maths and log timestamps are deterministic in tests.
struct DateSource: Sendable {
    var now: @Sendable () -> Date
    /// The calendar the month list is built in — the user's, or a fixed one in tests.
    var calendar: Calendar

    init(calendar: Calendar = .current, now: @escaping @Sendable () -> Date) {
        self.calendar = calendar
        self.now = now
    }

    static let system = DateSource { Date() }

    static func fixed(_ date: Date, calendar: Calendar = .utc) -> DateSource {
        DateSource(calendar: calendar) { date }
    }

    /// The `count` most recent months, newest first.
    func recentMonths(_ count: Int) -> [MonthKey] {
        MonthKey.recent(months: count, now: now(), calendar: calendar)
    }

    /// The month today falls into.
    var currentMonth: MonthKey {
        MonthKey(localOf: now(), calendar: calendar)
    }
}

extension Calendar {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}

/// How much room the device has. Injected so the storage guard can be tested without filling a disk.
protocol SpaceProvider: Sendable {
    var freeBytes: Int64 { get }
    var capacityBytes: Int64 { get }
}

extension SpaceProvider {
    /// Never eat into the last max(1 GB, 5 % of capacity).
    var reserveBytes: Int64 {
        max(1_073_741_824, Int64(Double(capacityBytes) * 0.05))
    }

    var usableBytes: Int64 {
        max(0, freeBytes - reserveBytes)
    }
}

struct DeviceSpaceProvider: SpaceProvider {
    let url: URL

    init(url: URL = URL.cachesDirectory) {
        self.url = url
    }

    var freeBytes: Int64 {
        // Previews are re-downloadable, non-critical files stored in Application Support (not
        // purgeable Caches). `importantUsage` includes aggressive purgeable space that iOS may not
        // reclaim fast enough during bulk writes, causing ENOSPC before the reserve trips. Prefer
        // opportunistic capacity, falling back to immediate capacity, then important usage.
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForOpportunisticUsageKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if let opportunistic = values.volumeAvailableCapacityForOpportunisticUsage {
            return opportunistic
        }
        if let immediate = values.volumeAvailableCapacity {
            return Int64(immediate)
        }
        return values.volumeAvailableCapacityForImportantUsage ?? 0
    }

    var capacityBytes: Int64 {
        let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey])
        return Int64(values?.volumeTotalCapacity ?? 0)
    }
}

/// A space provider a test can dial, including "the disk fills up while the run is going".
final class StubSpaceProvider: SpaceProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _free: Int64
    private var _capacity: Int64
    private var checks = 0
    private var dropTo: Int64?
    private var dropAfter = 0

    init(freeBytes: Int64, capacityBytes: Int64) {
        self._free = freeBytes
        self._capacity = capacityBytes
    }

    /// After `afterChecks` reads of `freeBytes`, start answering `bytes` instead — deterministic
    /// where flipping the value from another task would be a race.
    func drop(to bytes: Int64, afterChecks: Int) {
        lock.withLock {
            dropTo = bytes
            dropAfter = afterChecks
            checks = 0
        }
    }

    var freeBytes: Int64 {
        get {
            lock.withLock {
                checks += 1
                if let dropTo, checks > dropAfter { return dropTo }
                return _free
            }
        }
        set { lock.withLock { _free = newValue } }
    }

    var capacityBytes: Int64 { lock.withLock { _capacity } }
}
