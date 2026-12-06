import Foundation

/// Tidying up: every month that is fully looked at and has nothing left to push gives its
/// previews back. The Verdicts, the reviewed marks, the sync history and the log all stay, so a
/// tidied month keeps its fill on the ribbon and can be downloaded again any time.
///
/// A month with a pending Verdict is never touched: `DiscardEngine.discard` is called without
/// `force`, so the existing guard holds by construction.
struct TidyEngine: Sendable {
    let repository: Repository
    let discarder: DiscardEngine

    /// Discard every done month that still has previews. Returns what went, newest first.
    /// `only` limits it to the months the caller may touch now.
    @discardableResult
    func tidy(only allowed: Set<MonthKey>? = nil) async throws -> [MonthKey] {
        let done = try await repository.scopeSummaries()
            .filter { $0.isDone && $0.localCount > 0 && (allowed?.contains($0.key) ?? true) }
            .map(\.key)
            .sorted(by: >)

        var discarded: [MonthKey] = []
        var freed = 0
        for month in done {
            if case .discarded(let bytes, _) = try await discarder.discard(month) {
                discarded.append(month)
                freed += bytes
            }
        }

        guard !discarded.isEmpty else { return [] }
        let names = discarded.map(MonthText.long).joined(separator: ", ")
        await repository.log(
            .ok,
            "Tidied up: previews of \(names) removed, \(ByteText.short(freed)) freed",
            summary: true
        )
        return discarded
    }
}
