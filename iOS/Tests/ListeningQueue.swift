// xcrun swiftc Core/Headphone.swift iOS/PlaybackState.swift iOS/Tests/ListeningQueue.swift -o .build/queue && .build/queue
import Foundation

@main
enum QueueChecks {
    static func main() {
        var q = ListeningQueue()
        q.toggleShuffle()
        precondition(q.next() == nil && q.previous(seconds: 0).current == nil && q.upcoming.isEmpty)
        q.enqueue("x", first: false)
        q.jump(q.manual[0])
        q.loop = .all
        precondition(q.next() == nil && q.current == nil)
        q.manual.removeAll()
        q.loop = .off
        q.start(["a"], at: "a", context: .all, shuffle: true)
        precondition(q.next() == nil && q.previous(seconds: 3).current == "a")
        q.loop = q.loop.next
        precondition(q.loop == .all && q.next()?.current == "a")
        q.loop = q.loop.next
        precondition(q.loop == .one && q.next(automatic: true)?.current == "a")
        q.loop = q.loop.next
        precondition(q.loop == .off)
        let ids = ["a","b","c","d","e"]
        q.start(ids, at: "b", context: .album("Test", "Artist"), shuffle: false)
        q.elapsed = 45
        let restart = q.previous(seconds: 3.001)
        precondition(restart.current == "b" && restart.elapsed == 0)
        precondition(restart.previous(seconds: 0).current == "a")
        precondition(q.previous(seconds: 3).current == "a")
        for _ in 0..<100 {
            var mix = q
            mix.toggleShuffle()
            precondition(mix.current == "b" && mix.order.first == "b" && mix.elapsed == 45)
            precondition(Set(mix.order) == Set(ids) && mix.order.count == ids.count)
            mix = mix.next()!
            let playing = mix.current
            mix.toggleShuffle()
            precondition(mix.order == ids && mix.current == playing && !mix.shuffled)
        }
        q.enqueue("x", first: false)
        q.enqueue("x", first: false)
        q.enqueue("y", first: true)
        precondition(q.manual[1].id != q.manual[2].id)
        q.loop = .one
        precondition(q.next(automatic: true)?.current == "b" && q.next()?.current == "y")
        q.loop = .off
        let inserted = q.next(automatic: true)!
        precondition(inserted.previous(seconds: 0).current == "b")
        precondition(inserted.previous(seconds: 0).next()?.current == "y")
        precondition(inserted.next()?.next()?.next()?.current == "c")
        precondition(inserted.next()?.next()?.next()?.previous(seconds: 0).current == "x")
        q.jump(q.manual[1])
        precondition(q.current == "x" && q.manual.count == 1)
        q.manual.removeAll()
        q.jump("e")
        precondition(q.next(automatic: true) == nil)
        q.loop = .all
        precondition(q.next()?.current == "a" && q.next()?.previous(seconds: 3).current == "e")
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for context in [ListeningQueue.Context.all, .artist("Artist"), .album("Test", "Artist"), .playlist("11111111-1111-4111-8111-111111111101", "Evening Mix")] {
            q.start(ids, at: "d", context: context, shuffle: true)
            q.elapsed = 83.375
            q.enqueue("a", first: true)
            q.save(to: defaults)
            precondition(ListeningQueue.restore(from: defaults, available: Set(ids)) == q)
            precondition(ListeningQueue.restore(from: defaults, available: ["a"]) == nil)
            precondition(ListeningQueue.restore(from: defaults, available: ["d"])?.manual.isEmpty == true)
        }
        // Playlist duplicate tracks, positional start, upcoming jump, shuffle multiset & restore
        let dupes = ["a", "b", "a", "c"]
        let plCtx = ListeningQueue.Context.playlist("22222222-2222-4222-8222-222222222202", "Repeat Mix")
        q.loop = .off
        q.manual.removeAll()
        q.start(dupes, atIndex: 2, context: plCtx, shuffle: false)
        precondition(q.context == plCtx && q.current == "a" && q.upcoming == ["c"])
        precondition(q.previous(seconds: 0).current == "b")
        precondition(q.next()?.current == "c")
        q.start(dupes, atIndex: 0, context: plCtx, shuffle: false)
        precondition(q.upcoming == ["b", "a", "c"])
        var jumped = q
        jumped.jump(upcomingOffset: 1)
        precondition(jumped.current == "a" && jumped.upcoming == ["c"])
        for _ in 0..<50 {
            var mix = q
            mix.toggleShuffle()
            precondition(mix.order.first == "a" && mix.order.sorted() == dupes.sorted())
            mix.save(to: defaults)
            precondition(ListeningQueue.restore(from: defaults, available: Set(dupes)) == mix)
        }
        defaults.set(Data([0]), forKey: ListeningQueue.key)
        precondition(ListeningQueue.restore(from: defaults, available: Set(ids)) == nil)
        print("PASS smart previous, shuffle x100, repeat, manual priority, EOF, empty/single, playlists, restore and stale catalog")
    }
}
