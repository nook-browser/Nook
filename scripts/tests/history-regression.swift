import Foundation
import SwiftData

@main
struct HistoryRegression {
    static func main() async throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let container = try ModelContainer(for: HistoryEntity.self, configurations: ModelConfiguration(url: url))
        if CommandLine.arguments.contains("seed") {
            let context = ModelContext(container)
            context.insert(HistoryEntity(url: "https://legacy.example", title: "Legacy"))
            try context.save()
            print("Seeded pre-index schema")
            return
        }
        let store = await Task.detached { HistoryStore(modelContainer: container) }.value
        let onMain = await Task { @MainActor in await store.isOnMainThread() }.value
        precondition(!onMain, "A call from the main actor must not run on the main thread")
        let profile = UUID(), other = UUID()
        let now = Date()
        let legacy = URL(string: "https://legacy.example")!
        await store.addVisits([
            HistoryVisit(url: legacy, title: "Adopted", timestamp: now, tabId: nil, profileId: profile),
            HistoryVisit(url: legacy, title: "Other profile", timestamp: now, tabId: nil, profileId: other),
            HistoryVisit(url: legacy, title: "Old import", timestamp: now.addingTimeInterval(-1000), tabId: nil, profileId: profile)
        ])
        let all = await store.history(days: 7, profile: nil, offset: 0, limit: 100)
        precondition(all.entries.count == 2, "Nil-profile adoption must not merge another profile")
        let adopted = await store.history(days: 7, profile: profile, offset: 0, limit: 1)
        precondition(adopted.entries.count == 1 && !adopted.hasMore)
        precondition(adopted.entries[0].title == "Adopted" && adopted.entries[0].visitCount == 3)
        precondition(adopted.entries[0].lastVisited == now, "Old imports must preserve latest visit")
        let rows = (0..<1200).map { index in
            HistoryVisit(url: URL(string: "https://test.example/\(index)")!, title: "Café \(index)",
                         timestamp: now.addingTimeInterval(Double(index)), tabId: nil,
                         profileId: index.isMultiple(of: 2) ? profile : other)
        }
        await store.addVisits(rows)
        let page = await store.search(query: "CAFÉ", profile: profile, offset: 50, limit: 50)
        precondition(page.entries.count == 50 && page.hasMore)
        precondition(page.entries.first?.title == "Café 1098", "Profile filtering must precede pagination")
        let last = await store.search(query: "Café", profile: profile, offset: 550, limit: 50)
        precondition(last.entries.count == 50 && !last.hasMore)
        await store.clear(days: 0, profile: profile)
        let otherEntries = await store.history(days: 7, profile: other, offset: 0, limit: 1000)
        precondition(otherEntries.entries.count == 601, "Clearing one profile must preserve another")
        let stale = now.addingTimeInterval(-Double(HistoryManager.retentionDays + 1) * 86_400)
        await store.addVisits([HistoryVisit(url: URL(string: "https://stale.example")!, title: "Stale", timestamp: stale, tabId: nil, profileId: other)])
        let manager = await MainActor.run { HistoryManager(context: ModelContext(container), profileId: profile) }
        manager.addVisit(url: URL(string: "https://queued.example")!, title: "Queued", tabId: nil)
        let queued = await manager.searchHistory(query: "queued")
        precondition(queued.count == 1, "Reads must wait for queued writes")
        let pruned = await store.history(days: HistoryManager.retentionDays * 2, profile: other, offset: 0, limit: 1000)
        precondition(!pruned.entries.contains { $0.title == "Stale" }, "The launch prune must reach every space, not only the launch one")
        manager.addVisit(url: URL(string: "https://private.example")!, title: "Private", tabId: nil, isEphemeral: true)
        let privateRows = await manager.searchHistory(query: "private.example")
        precondition(privateRows.isEmpty)
        // Clearing a range takes what was visited inside it, in one profile only.
        let ages: [Double] = [0.5, 5, 20, 24 * 3, 24 * 20, 24 * 60]
        let ranged = UUID(), bystander = UUID()
        for owner in [ranged, bystander] {
            await store.addVisits(ages.map { HistoryVisit(url: URL(string: "https://age.example/\($0)")!, title: "Age", timestamp: Date().addingTimeInterval(-$0 * 3600), tabId: nil, profileId: owner) })
        }
        let rangedManager = await MainActor.run { HistoryManager(context: ModelContext(container), profileId: ranged) }
        for (range, left) in zip(HistoryRange.allCases, [5, 4, 3, 2, 1, 0, 0]) {
            rangedManager.clearHistory(range)
            let rest = await rangedManager.getHistory(days: HistoryManager.retentionDays, limit: 100)
            precondition(rest.entries.count == left, "\(range) left \(rest.entries.count) pages, expected \(left)")
        }
        let kept = await store.history(days: HistoryManager.retentionDays, profile: bystander, offset: 0, limit: 5000)
        precondition(kept.entries.count == ages.count, "Clearing a range must preserve another profile")

        // A deletion past one batch removes exactly the rows named.
        let bulk = UUID()
        await store.addVisits((0..<1100).map { HistoryVisit(url: URL(string: "https://bulk.example/\($0)")!, title: "Bulk", timestamp: now, tabId: nil, profileId: bulk) })
        let bulkRows = await store.history(days: 7, profile: bulk, offset: 0, limit: 5000).entries
        let removed = await store.delete(bulkRows.dropLast().map(\.id))
        let survivors = await store.history(days: 7, profile: bulk, offset: 0, limit: 5000).entries
        precondition(removed.count == 1099 && survivors.map(\.id) == [bulkRows.last!.id], "Bulk deletion must match its ids")
        print("PASS: range clearing, bulk deletion, index migration, profile isolation/adoption, batched writes, recency, localized paginated search, write ordering, incognito and retention across spaces")
    }
}

extension HistoryStore {
    func isOnMainThread() -> Bool { Thread.isMainThread }
}
