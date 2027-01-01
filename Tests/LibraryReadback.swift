import Foundation
import SwiftUI

let ice = Color.blue
private final class FakeTap: AudioStream {
    var fail = true
    var holdStart = false
    var failStop = false
    var holdStop = false
    private(set) var cancelled = false
    private(set) var starts = 0
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private(set) var running = false
    func start(route: AudioRoute, intent: Progress, tone: Tone, bypass: Bool) throws -> Double {
        starts += 1
        if fail { fail = false; throw ControlError("Synthetic capture failure") }
        if holdStart {
            holdStart = false
            entered.signal()
            guard release.wait(timeout: .now() + 3) == .success, !intent.isCancelled else {
                cancelled = intent.isCancelled
                throw ControlError("Cancelled fixture start")
            }
        }
        precondition(!running)
        running = true
        return 48000
    }
    func stop() throws {
        if holdStop {
            holdStop = false
            entered.signal()
            _ = release.wait(timeout: .now() + 3)
        }
        if failStop { failStop = false; throw ControlError("Synthetic detach failure") }
        running = false
    }
    func peak() throws -> Double { 0 }
    func apply(_ tone: Tone, bypass: Bool) {}
}

enum TestOutput {
    static var studio = false
    static var route = PhoneRoute(identity: "test", label: "Test", wired: true)
    static var starts = 0
    static var lastTone = PhoneTone()
    static var lastGain = 0.0
    static let blocked = DispatchSemaphore(value: 0)
    static let resume = DispatchSemaphore(value: 0)
    static var holdRender = false
    static func started(_ tone: PhoneTone, _ gain: Double) {
        if studio {
            if holdRender {
                holdRender = false
                blocked.signal()
                _ = resume.wait(timeout: .now() + 3)
            }
            lastTone = tone
            lastGain = gain
            starts += 1
            return
        }
        precondition(tone.reference == .sony && tone.air == -1 && gain == -4)
        starts += 1
    }
}

private final class FakeMedia: LibraryMediaOutput {
    var track: String?
    var action: ((LibraryKey) -> Void)?
    func register(_ handler: @escaping (LibraryKey) -> Void) {
        precondition(action == nil)
        action = handler
    }
    func publish(_ song: OwnedSong, state: PhonePlayback, art: NSImage?) {
        precondition(state.isPlaying && action != nil)
        track = song.id
    }
    func release() { track = nil; action = nil }
}

private final class PlayerDefaults: UserDefaults {
    private var data: Data?
    override func data(forKey key: String) -> Data? { data }
    override func set(_ value: Any?, forKey key: String) { data = value as? Data }
}

@main
struct ClientTest {
    @MainActor static func playerTests(_ api: LibraryClient, _ song: OwnedSong, _ folder: URL) async throws {
        var initial = PlayOrder()
        initial.start([0, 1, 2], at: nil, shuffled: false)
        initial.enqueue(2, first: true)
        precondition(initial.advance(from: nil) == 2)
        precondition(initial.previous(from: 2, seconds: 3) == 2 && initial.upcoming == [0, 1, 2])
        var order = PlayOrder()
        order.start([0, 1, 2, 3], at: 1, shuffled: false, source: .search)
        precondition(order.previous(from: 1, seconds: 3.001) == 1)
        precondition(order.previous(from: 1, seconds: 3) == 0)
        for _ in 0..<20 {
            order.setShuffle(true, current: 2)
            precondition(order.upcoming.sorted() == [0, 1, 3])
            order.setShuffle(false, current: 2)
            precondition(order.upcoming == [3])
        }
        order.enqueue(5, first: false)
        order.enqueue(4, first: true)
        precondition(order.upcoming == [4, 5, 3])
        order.move(1, to: 0)
        precondition(order.upcoming == [5, 4, 3])
        order.remove(0)
        order.enqueue(5, first: false)
        var refreshed = order
        refreshed.remap([0: 1, 1: 2, 2: 3, 3: 4, 4: 5, 5: 6], newCount: 7)
        precondition(refreshed.upcoming == [5, 6, 4])
        precondition(order.advance(from: 2) == 4 && order.advance(from: 4, automatic: true) == 5)
        precondition(order.previous(from: 5, seconds: 0) == 4 && order.upcoming == [5, 3])
        order.clear()
        precondition(order.advance(from: 4) == 3 && order.advance(from: 3, automatic: true) == nil)
        order.mode = order.mode.next
        precondition(order.advance(from: 3, automatic: true) == 0)
        order.mode = order.mode.next
        precondition(order.advance(from: 0, automatic: true) == 0 && order.advance(from: 0) == 1)
        order.mode = order.mode.next
        precondition(order.mode == .off && order.advance(from: 1, offset: 1) == 3)
        print("PASS smart previous, shuffle, manual priority, jump, all repeat modes")

        var library = PlayOrder()
        library.start([0, 1, 2], at: 1, shuffled: false)
        library.enqueue(2, first: false)
        library.remap([0: 2, 1: 0], newCount: 4)
        precondition(library.manual.isEmpty && library.upcoming == [1, 2, 3])
        library.setShuffle(true, current: 0)
        library.remap([0: 0, 1: 1, 2: 2], newCount: 5)
        precondition(library.upcoming.sorted() == [1, 2, 3, 4])
        for source in [PlayOrder.Source.album("Only"), .artist("Only"), .search] {
            var filtered = PlayOrder()
            filtered.start([0, 1, 2], at: 0, shuffled: false, source: source)
            filtered.enqueue(2, first: false)
            precondition(filtered.advance(from: 0) == 2)
            filtered.setShuffle(true, current: 2)
            filtered.setShuffle(false, current: 2)
            filtered.remap([0: 0, 1: 1, 2: 2], newCount: 4)
            precondition(filtered.source == source && filtered.upcoming == [1, 2])
            precondition(filtered.previous(from: 2, seconds: 1) == 0 && filtered.upcoming == [2, 1, 2])
        }
        let store = PlayerDefaults()
        let previous = Playback()
        previous.preferences = store
        previous.catalog = [QueueEntry(title: song.title, artist: song.artist, song: song)]
        previous.index = 0
        previous.state.position = 0.125
        previous.plan.shuffle = true
        previous.plan.mode = .one
        previous.rememberPosition()
        let tap = FakeTap()
        tap.fail = false
        let route = AudioRoute(id: 1, key: "player", title: "Test", rate: 48000, headphones: true)
        let model = AudioModel(stream: tap, current: { route }, inbox: LocalInbox(home: folder), autoEnhance: true)
        defer { model.shutdown() }
        model.deck.preferences = store
        let media = FakeMedia()
        precondition(model.deck.media == nil)
        model.deck.media = LibraryMedia(media)
        let before = TestOutput.starts
        precondition(model.refreshCatalog([song, song], api))
        try await wait { model.playing }
        precondition(!model.inLibrary && model.deck.worker == nil && TestOutput.starts == before)
        precondition(model.deck.index == 0 && model.deck.state.position == 0.125 && !model.deck.state.loaded)
        precondition(model.deck.plan.shuffle && model.deck.plan.mode == .one && media.track == nil)
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        precondition(!tap.running && model.deck.state.position == 0.125)
        precondition(media.track == song.id)
        let worker = model.deck.worker
        model.deck.state.position = 3.1
        let staleKey = media.action
        media.action?(.previous)
        try await wait { model.deck.state.position == 0 && model.deck.state.isPlaying }
        precondition(model.deck.worker === worker)
        let status = try model.handle(LocalCommand(op: "playback", revision: model.revision,
            expires: 0, patch: nil, original: nil, shuffle: false, repeat: .off))
        precondition(status.shuffle == false && status.repeat == .off && status.queueCount == 1)
        precondition(model.deck.worker === worker && model.deck.state.isPlaying)
        func finish() {
            var end = model.deck.state
            end.isPlaying = false
            end.position = end.duration
            end.message = "Finished"
            model.deck.worker?.notify?(.state(end))
        }
        model.editPlan { $0.mode = .one }
        let originalGain = model.deck.gain
        model.adjustGain(originalGain == -13 ? -12 : -13)
        let draftGain = model.deck.gain
        precondition(model.unsavedTrack)
        finish()
        try await wait { model.deck.state.position == 0 && model.deck.state.isPlaying }
        precondition(model.deck.worker === worker && model.deck.index == 0)
        precondition(model.unsavedTrack && model.deck.gain == draftGain)
        model.adjustGain(originalGain)
        precondition(!model.unsavedTrack)
        model.editPlan { $0.mode = .off }
        finish()
        try await wait { model.deck.index == 1 && model.deck.state.isPlaying }
        precondition(!tap.running && model.deck.worker !== worker)
        staleKey?(.pause)
        precondition(model.inLibrary && model.deck.state.isPlaying)
        finish()
        try await wait { model.playing && !model.inLibrary && !model.deck.draining }
        precondition(tap.running && media.track == nil)
        model.playSelection([1], shuffled: false, source: .album("Synthetic album"))
        precondition(model.deck.plan.upcoming.isEmpty && model.deck.plan.source.name == "Synthetic album")
        _ = try model.handle(LocalCommand(op: "playback", revision: model.revision,
            expires: 0, patch: nil, original: nil, action: "pause"))
        try await wait { model.playing && !model.deck.draining && !model.stopping }
        precondition(model.deck.index == nil && model.deck.plan.retry?.index == 1)
        model.toggleTrack()
        try await wait { model.deck.index == 1 && model.deck.state.isPlaying }
        model.chooseTrack(1, play: false, order: model.deck.plan)
        try await wait { model.deck.state.loaded && !model.deck.draining }
        precondition(model.deck.plan.source == .album("Synthetic album") && model.deck.plan.upcoming.isEmpty)
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        model.deck.worker?.send(.seek(0.25))
        try await wait { model.deck.state.position == 0.25 }
        media.action?(.toggle)
        try await wait { model.playing && !model.deck.draining }
        let restored = Playback()
        restored.preferences = store
        restored.catalog = model.deck.catalog
        restored.restorePosition()
        precondition(restored.state.position == 0.25 && restored.selected?.song?.id == song.id)
        precondition(media.track == nil)
        let extras = (1...3).map { i in
            OwnedSong(id: String(repeating: String(i), count: 64), title: "Test \(i)", artist: "Fixture", album: "Demo", ext: "wav")
        }
        precondition(model.refreshCatalog([song] + extras, api))
        model.deck.plan.start([0, 1, 2], at: 0, shuffled: false, source: .artist("Fixture"))
        model.deck.plan.enqueue(3, first: false)
        let parkedWorker = model.deck.worker
        precondition(model.refreshCatalog([extras[2], extras[1], song], api))
        precondition(model.deck.selected?.song?.id == song.id && model.deck.worker === parkedWorker)
        let upcomingIDs = model.deck.plan.upcoming.map { model.deck.catalog[$0].song?.id }
        precondition(upcomingIDs == [extras[2].id, extras[1].id])
        print("PASS manual-first Previous, Repeat One with draft and refreshed queue song IDs")
        print("PASS retry after cancellation, single-album scope, media release and saved pause position")
        print("PASS cold resume, offline seek, mode control, auto-advance and System handoff")
    }


    @MainActor static func wait(line: Int = #line, _ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Timed out at line \(line)")
    }

    @MainActor static func stress(_ api: LibraryClient, _ song: OwnedSong, _ folder: URL) async throws {
        var route = AudioRoute(id: 1, key: "stress", title: "Test", rate: 48000, headphones: true)
        let tap = FakeTap()
        tap.fail = false
        let model = AudioModel(stream: tap, current: { route }, inbox: LocalInbox(home: folder), autoEnhance: true)
        defer { model.shutdown() }
        precondition(model.refreshCatalog(Array(repeating: song, count: 64), api))
        try await wait { model.playing }
        precondition(model.enhancementEnabled && tap.running)
        model.togglePower()
        try await wait { !model.stopping && !model.active && !model.desired }
        print("PASS automatic launch with idle 64-row Library and explicit Off")
        tap.holdStart = true
        model.togglePower()
        try await wait { tap.entered.wait(timeout: .now()) == .success }
        precondition(model.desired && !model.playing)
        model.togglePower()
        precondition(model.stopping && !model.desired)
        model.togglePower()
        tap.release.signal()
        try await wait { model.playing && !model.stopping }
        model.togglePower()
        try await wait { !model.stopping && !model.active && !model.desired }
        precondition(!tap.running && tap.cancelled && model.failure == nil)
        print("PASS Stop during HAL setup and immediate Start during teardown")
        model.togglePower()
        try await wait { model.playing }
        let beforeFailure = tap.starts
        tap.failStop = true
        model.togglePower()
        model.togglePower()
        try await wait { !model.stopping && model.failure != nil }
        precondition(!model.desired && !model.playing && tap.starts == beforeFailure)
        // Retire the retained handle before starting again.
        model.togglePower()
        try await wait { !model.stopping && !tap.running }
        tap.fail = true
        model.togglePower()
        try await wait { !model.stopping && model.failure != nil }
        model.retrySystem()
        try await wait { model.playing }
        print("PASS failed detach suppresses queued start and failed setup permits Retry")
        let playCount = TestOutput.starts
        tap.holdStop = true
        tap.failStop = true
        model.chooseTrack(0, play: true)
        try await wait { tap.entered.wait(timeout: .now()) == .success }
        try await wait { model.deck.record != nil }
        precondition(model.stopping && !model.deck.state.isPlaying && TestOutput.starts == playCount)
        tap.release.signal()
        try await wait { !model.stopping && model.failure != nil && model.deck.state.loaded }
        precondition(!model.deck.resume && TestOutput.starts == playCount && !model.deck.state.isPlaying)
        model.retrySystem()
        try await wait { model.playing && !model.deck.draining }
        tap.holdStop = true
        model.toggleTrack()
        try await wait { tap.entered.wait(timeout: .now()) == .success }
        try await Task.sleep(for: .milliseconds(80))
        precondition(TestOutput.starts == playCount && !model.deck.state.isPlaying)
        tap.release.signal()
        try await wait { model.deck.state.isPlaying }
        TestOutput.holdRender = true
        model.deck.worker?.send(.seek(0.1))
        try await wait { TestOutput.blocked.wait(timeout: .now()) == .success }
        let beforePause = tap.starts
        model.toggleTrack()
        try await Task.sleep(for: .milliseconds(100))
        precondition(model.deck.draining && tap.starts == beforePause)
        TestOutput.resume.signal()
        try await wait { model.playing && !model.deck.draining }
        print("PASS held and failed detach, Retry, delayed file drain blocks HAL")
        for index in 0..<8 {
            model.chooseTrack(index, play: true)
            try await wait { model.deck.state.isPlaying }
            precondition(!tap.running && !model.desired && model.inLibrary)
            let worker = model.deck.worker
            let before = tap.starts
            model.toggleTrack()
            precondition(model.desired && model.deck.draining)
            if index.isMultiple(of: 2) {
                model.togglePower()
                try await wait { !model.deck.draining && !model.stopping }
                precondition(tap.starts == before && !model.desired && !model.active && !tap.running && !model.deck.state.isPlaying)
                model.togglePower()
            }
            try await wait { model.playing && !model.deck.state.isPlaying }
            precondition(tap.starts == before + 1 && tap.running && !model.deck.draining && !model.deck.resume)
            model.toggleTrack()
            try await wait { model.deck.state.isPlaying }
            precondition(model.deck.worker === worker && !tap.running)
            model.togglePower()
            precondition(!model.enhancementEnabled && model.deck.state.isPlaying && !model.desired)
            model.deck.worker?.send(.seek(0.2))
            await worker?.drained()
            let (expectedOffTone, expectedOffGain) = model.deck.renderSettings(model.tone, bypass: model.bypass, enabled: false)
            precondition(expectedOffTone.bypass && TestOutput.lastTone == expectedOffTone && TestOutput.lastGain == expectedOffGain)
            model.togglePower()
            precondition(model.enhancementEnabled && model.inLibrary && !tap.running)
            model.toggleTrack()
            try await wait { model.playing && !model.deck.state.isPlaying }
            precondition(model.failure == nil && !model.stopping && !model.deck.draining)
        }
        print("PASS 8 Library Play Pause auto-resume Play Enhancement Off On cycles and drain cancellation")
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        model.toggleTrack()
        model.sleep()
        try await wait { !model.stopping && !model.deck.draining }
        precondition(!tap.running && !model.playing)
        model.wake()
        try await wait { model.playing }
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        model.toggleTrack()
        model.disconnectLibrary()
        try await wait { model.playing && !model.deck.draining && model.deck.worker == nil }
        precondition(model.refreshCatalog([song], api))
        model.chooseTrack(0, play: true)
        model.disconnectLibrary()
        try await wait { model.playing && model.deck.index == nil && !model.stopping }
        precondition(!model.deck.resume && !model.deck.draining && model.failure == nil)
        print("PASS sleep during drain, disconnect during pause and disconnect during load")
        precondition(model.refreshCatalog([song], api))
        model.togglePower()
        try await wait { !model.stopping }
        model.chooseTrack(0, play: true)
        try await wait { model.deck.state.isPlaying }
        let (expectedDryTone, expectedDryGain) = model.deck.renderSettings(model.tone, bypass: model.bypass, enabled: false)
        precondition(expectedDryTone.bypass && TestOutput.lastTone == expectedDryTone && TestOutput.lastGain == expectedDryGain)
        model.meter.level = 0.5
        model.toggleTrack()
        try await wait { !model.deck.draining }
        precondition(model.meter.level == 0 && !tap.running)
        model.togglePower()
        try await wait { model.playing }
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        model.adjustGain(-13)
        model.deck.worker?.send(.seek(model.deck.state.duration))
        try await wait { model.playing && model.parkedDraft }
        route = AudioRoute(id: 2, key: "new", title: "Other", rate: 48000, headphones: false)
        model.refreshRoute()
        try await wait { model.playing && !model.stopping }
        model.toggleTrack()
        try await wait { !model.stopping }
        precondition(model.unsavedTrack && model.deck.gain == -13 && model.deck.pendingProfile != nil && !model.active)
        model.restore()
        try await wait { model.playing && !model.parkedDraft }
        print("PASS dry file render, paused OUT, track end and cross-output draft recovery")

        let gate = folder.appendingPathComponent("hold-open")
        try Data().write(to: gate)
        model.chooseTrack(0, play: true)
        try await wait { FileManager.default.fileExists(atPath: folder.appendingPathComponent("opening").path) }
        model.adjustGain(-12)
        try FileManager.default.removeItem(at: gate)
        try await wait { model.playing && !model.deck.draining && model.parkedDraft }
        precondition(!model.deck.state.loaded && model.deck.notice.contains("Cannot play"))
        model.chooseTrack(0, play: true)
        try await wait { !model.stopping }
        precondition(model.unsavedTrack && model.deck.gain == -12 && !model.active)
        model.restore()
        try await wait { model.playing && !model.deck.draining && !model.parkedDraft }
        let missing = OwnedSong(id: String(repeating: "f", count: 64), title: "Missing", artist: "", album: "", ext: "flac")
        precondition(model.refreshCatalog([missing], api))
        model.chooseTrack(0, play: true)
        try await wait { model.playing && !model.deck.notice.isEmpty }
        precondition(!model.deck.resume && model.deck.index == nil)
        for list in [[song, missing, song], [song, missing]] {
            precondition(model.refreshCatalog(list, api))
            model.chooseTrack(1, play: true, position: 0.125)
            try await wait { model.playing && model.deck.plan.retry?.index == 1 }
            precondition(model.deck.plan.retry?.position == 0.125)
            if list.count == 3 {
                model.toggleTrack()
            } else {
                _ = try model.handle(LocalCommand(op: "playback", revision: model.revision,
                    expires: 0, patch: nil, original: nil, action: "play"))
            }
            precondition(model.deck.index == 1 && model.deck.pendingSeek == 0.125)
            try await wait { model.playing && model.deck.index == nil && !model.stopping }
        }
        print("PASS failed open with dirty draft, middle and last track retry via UI and control API")

        precondition(model.refreshCatalog([song], api))
        for resume in [false, true] {
            model.chooseTrack(0, play: true)
            try await wait { model.deck.state.isPlaying }
            let hold = folder.appendingPathComponent("hold-save")
            let saving = folder.appendingPathComponent("saving")
            try Data().write(to: hold)
            model.adjustGain(resume ? -7 : -8)
            model.remember(model.revision)
            try await wait { FileManager.default.fileExists(atPath: saving.path) }
            model.toggleTrack()
            try await wait { !model.deck.state.isPlaying }
            precondition(model.deck.saving && !tap.running)
            if resume {
                model.toggleTrack()
                try await wait { model.deck.state.isPlaying }
            }
            try FileManager.default.removeItem(at: hold)
            try await wait { !model.deck.saving }
            try FileManager.default.removeItem(at: saving)
            if resume { precondition(model.deck.state.isPlaying && !model.desired) }
            else { try await wait { model.playing } }
        }
        print("PASS paused save completion and resumed playback during held save")
        model.adjustGain(-15)
        model.sleep()
        try await wait { !model.deck.state.isPlaying && !model.stopping }
        model.wake()
        try await wait { model.playing && model.parkedDraft }
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        precondition(model.unsavedTrack && model.deck.gain == -15)
        model.restore()
        model.deck.worker?.send(.open(folder.appendingPathComponent("unavailable.wav"), owned: PhoneTone()))
        try await wait { model.playing && !model.deck.draining && model.deck.notice.contains("Cannot play") }
        precondition(!model.deck.resume && !model.deck.state.isPlaying)
        print("PASS sleeping with a draft and playback error return to system enhancement")
    }

    @MainActor static func main() async throws {
        precondition(!AudioModel.automaticLaunch) // Tests/library passes -autoEnhance NO.
        let env = ProcessInfo.processInfo.environment
        func client() throws -> LibraryClient {
            try LibraryClient(address: env["AEQ_LIBRARY_URL"]!, token: env["AEQ_LIBRARY_TOKEN"]!)
        }
        let mac = try client(), phone = try client()
        let song = try await mac.list().first { $0.ext == "wav" && $0.title == "Fixture" }!
        let tagged = try await mac.list().first { $0.title == "Artwork" }!
        let row = try await mac.cover(tagged)
        let hero = try await mac.cover(tagged)
        precondition(row === hero && NSImage(cgImage: hero, size: .zero).size.width > 0)
        precondition(displayDB(-0.004) == "0.00 dB" && displayDB(-0.0) == "0.00 dB")
        precondition(displayDB(-0.25) == "-0.25 dB" && displayDB(0.25) == "+0.25 dB")
        let initial = try await phone.record(song)
        var values = initial.presets["sony"]!.values
        precondition(values.space == 0.3 && values.boost == 0.1)
        values.air = -1
        let saved = try await phone.record(song, saving: (.sony, 1, values))
        precondition(saved.presets["sony"]?.revision == 2)
        let latest = try await mac.record(song)
        precondition(latest.presets["sony"]?.values == values)
        do {
            _ = try await mac.record(song, saving: (.sony, 1, values))
            fatalError("stale edit accepted")
        } catch LibraryClient.Failure.conflict {}
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let first = try await mac.download(song, into: folder)
        let cached = try await phone.download(song, into: folder)
        precondition(first == cached)
        let token = env["AEQ_LIBRARY_TOKEN"]!
        let url = env["AEQ_LIBRARY_URL"]!
        let padded = " \t" + url + "///\n"
        let secret = "\n" + token + " \r\n"
        try await mac.verifyLocalServer()
        let privateFile = folder.appendingPathComponent("token")
        let login = LibraryLogin(account: env["TEST_ACCOUNT"]!, file: privateFile)
        defer { _ = login.forget() }
        precondition(LibraryLogin.address("http://localhost:47832///") == LibraryLogin.loopback)
        for _ in 0..<2 {
            do {
                _ = try await LibraryClient.verifiedCatalog((env["IMPOSTOR"]!, token), login: login)
                fatalError("accepted missing or incorrect proof")
            } catch LibraryClient.Failure.unauthorized {}
        }
        for name in ["linked", "missing", "fifo", "oversize"] {
            var invalid = login
            invalid.file = folder.appendingPathComponent(name)
            precondition(invalid.local() == nil)
        }
        precondition(login.automatic().pair?.0 == LibraryLogin.loopback && login.automatic().pair?.1 == token)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: privateFile.path)
        precondition(login.local() == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: privateFile.path)
        try Data("invalid".utf8).write(to: privateFile)
        precondition(login.local() == nil)
        try Data(secret.utf8).write(to: privateFile)
        var localLogin = login
        localLogin.localOrigin = url
        let expired = try LibraryClient(address: url, token: UUID().uuidString)
        let rotated = try await expired.rotatedLocalClient(login: localLogin)
        precondition(rotated != nil)
        let (_, localSongs) = try await LibraryClient.verifiedCatalog(localLogin.automatic().pair!, login: localLogin)
        precondition(!localSongs.isEmpty)
        let firstLaunch = OwnedPlayer(cache: folder)
        firstLaunch.login = login
        firstLaunch.connect(padded, secret, remember: true)
        try await wait { !firstLaunch.busy }
        precondition(firstLaunch.connected && login.load()?.0 == url && login.load()?.1 == token)
        try Data(UUID().uuidString.utf8).write(to: privateFile)
        precondition(login.automatic().pair?.0 == url && login.automatic().pair?.1 == token)
        let stale = try await mac.rotatedLocalClient(login: localLogin)
        precondition(stale == nil)
        _ = try await LibraryClient.verifiedCatalog(localLogin.automatic().pair!, login: localLogin)
        do {
            _ = try await expired.rotatedLocalClient(login: localLogin)
            fatalError("accepted two expired credentials")
        } catch LibraryClient.Failure.unauthorized {}
        let relaunched = OwnedPlayer(cache: folder)
        relaunched.login = login
        relaunched.restore()
        relaunched.close(disconnect: true)
        precondition(!relaunched.restoring && !relaunched.connected)
        relaunched.restore(onEntry: true)
        try await wait { !relaunched.restoring }
        precondition(relaunched.connected && !relaunched.songs.isEmpty)
        relaunched.close(disconnect: true)
        relaunched.restore()
        precondition(!relaunched.restoring && !relaunched.connected)
        relaunched.restore(onEntry: true)
        try await wait { relaunched.connected }
        relaunched.forget()
        relaunched.restore()
        precondition(!relaunched.restoring && login.load() == nil)
        precondition(login.store(address: env["OUTAGE"]!, token: token))
        relaunched.restore(onEntry: true)
        try await wait { !relaunched.restoring }
        precondition(!relaunched.connected && relaunched.message.contains("temporarily"))
        relaunched.forget()
        relaunched.restore()
        precondition(!relaunched.restoring && login.load() == nil)
        precondition(login.store(address: env["OUTAGE"]!, token: token))
        relaunched.restore(onEntry: true)
        try await wait { !relaunched.restoring }
        precondition(!relaunched.connected && relaunched.message.contains("temporarily"))
        relaunched.restore()
        try await wait { relaunched.connected }
        relaunched.close(disconnect: true)
        precondition(login.store(address: url, token: UUID().uuidString))
        relaunched.restore(onEntry: true)
        try await wait { !relaunched.restoring }
        precondition(relaunched.message.contains("401") && !LibraryClient.retryable(LibraryClient.Failure.unauthorized))
        precondition(login.store(address: padded, token: secret))
        for (address, value, reason) in [(url, " \n", "Enter"), ("http://example.org", token, "Invalid server URL"),
                                         (url, UUID().uuidString, "401")] {
            do {
                _ = try await LibraryClient(address: address, token: value).list()
                fatalError("unexpected valid credentials")
            } catch { precondition(LibraryClient.message(error).contains(reason)) }
        }
        precondition(LibraryClient.message(URLError(.cannotConnectToHost)).contains("unreachable"))
        let trap = try LibraryClient(address: env["TRAP"]!, token: token)
        for address in ["http://example.invalid", "https://user@localhost"] {
            precondition((try? LibraryClient(address: address, token: token)) == nil)
        }
        do { _ = try await trap.list(); fatalError() } catch LibraryClient.Failure.unavailable {}
        do { _ = try await trap.record(song); fatalError() } catch LibraryClient.Failure.invalid {}
        do {
            _ = try RangeDecoder(trap, song, lifetime: RangeLifetime())
            fatalError("Range decoder accepted HTTP 200 instead of 206")
        } catch LibraryClient.Failure.invalid {}
        let delayed = OwnedSong(id: String(repeating: "a", count: 64), title: "", artist: "", album: "", ext: "wav")
        let lifetime = RangeLifetime()
        let started = Date()
        let opening = Task.detached { try? RangeDecoder(trap, delayed, lifetime: lifetime) }
        try await Task.sleep(for: .milliseconds(150))
        lifetime.cancel()
        let cancelled = await opening.value
        precondition(cancelled == nil && Date().timeIntervalSince(started) < 1)
        var ramp = LibraryGain(-6)
        precondition(abs(ramp.level - 0.501187) < 0.00001)
        ramp.target = 1
        var levels: [Float] = []
        ramp.render(128) { _, value in levels.append(value) }
        precondition(levels == levels.sorted() && levels.first! < 0.51 && levels.last == 1)
        let bytes = try Data(contentsOf: first)
        _ = try await trap.download(song, into: folder) // Must use the verified cache.
        try Data("corrupt".utf8).write(to: first)
        do { _ = try await trap.download(song, into: folder); fatalError() } catch LibraryClient.Failure.invalid {}
        let restored = try await mac.download(song, into: folder)
        let repaired = try Data(contentsOf: restored)
        precondition(bytes == repaired)

        let player = OwnedPlayer(cache: folder)
        player.change(.sony)
        player.connect(env["AEQ_LIBRARY_URL"]!, token, remember: false)
        try await wait { player.connected }
        player.songs = [tagged, song]
        player.choose(tagged)
        try await wait { player.playback.loaded && player.cover != nil }
        precondition(player.adjacent(-1) == nil && player.adjacent(1) == song)
        player.step(1)
        try await wait { player.selection == song && player.playback.loaded }
        precondition(player.selection == song && player.cover == nil && player.adjacent(1) == nil)
        values.gain = -4
        values.boost = 0.3
        _ = try await mac.record(song, saving: (.sony, 2, values))
        player.values.bass = 3
        precondition(player.adjacent(-1) == nil)
        await player.poll()
        precondition(player.dirty && player.values.bass == 3)
        player.save()
        try await wait { !player.busy }
        precondition(player.dirty && player.values.bass == 3 && player.message.contains("elsewhere"))
        player.change(.sony)
        player.playback.isPlaying = true
        await player.poll()
        precondition(player.setting?.revision == 2 && player.values.boost == 0.1)
        player.playback.isPlaying = false
        await player.poll()
        precondition(player.setting?.revision == 3)
        player.reload(play: true)
        player.pause()
        try await wait { !player.busy }
        player.toggle()
        try await wait { player.playback.isPlaying }
        precondition(TestOutput.starts == 1)
        // The native calibration save uses the existing revision-checked PUT.
        let calibration = player.blindSource!
        precondition(calibration.valid() && calibration.library)
        var candidate = calibration.base
        candidate.presence = 1.25
        let savedCalibration = await calibration.save(candidate)
        precondition(savedCalibration)
        try await wait { !player.busy }
        let calibrated = try await phone.record(song)
        precondition(calibrated.presets["sony"]?.values.presence == 1.25)
        precondition(calibrated.presets["sony"]?.values.gain == -4)
        precondition(!calibration.valid() && !player.dirty)
        let beforeRouteChange = player.blindSource!
        player.routeChanged()
        try await wait { !player.playback.isPlaying }
        TestOutput.route = PhoneRoute(identity: "speaker", label: "Speaker", wired: false)
        precondition(!beforeRouteChange.valid())
        let rejected = await beforeRouteChange.save(candidate)
        precondition(!rejected && !player.busy)
        player.toggle()
        try await wait { !player.message.isEmpty }
        precondition(TestOutput.starts == 1)
        player.syncOutput("new", active: .flat)
        precondition(player.profile == .flat)
        player.change(.sony)
        player.values.bass = 4
        player.syncOutput("another", active: .flat)
        precondition(player.pendingProfile == .flat && player.profile == .sony && player.dirty)
        player.save()
        player.pause() // A source handoff must not cancel an in-flight save.
        try await wait { !player.busy }
        precondition(player.profile == .flat && !player.dirty)
        let updated = try await phone.record(song)
        precondition(updated.presets["sony"]?.values.bass == 4)
        player.reload(play: true)
        player.close(disconnect: true)
        try await Task.sleep(for: .milliseconds(120))
        precondition(!player.connected && player.record == nil && TestOutput.starts == 1)
        TestOutput.studio = true
        let steps = OwnedPlayer(cache: folder)
        steps.connect(env["AEQ_LIBRARY_URL"]!, token, remember: false)
        try await wait { steps.connected }
        steps.songs = [tagged, song]
        steps.choose(tagged)
        try await wait { steps.playback.loaded }
        steps.toggle()
        try await wait { steps.playback.isPlaying }
        steps.step(1)
        try await wait { steps.selection == song && steps.playback.isPlaying }
        let beforePause = TestOutput.starts
        steps.step(-1)
        steps.pause()
        try await wait { steps.selection == tagged && steps.playback.loaded }
        precondition(!steps.playback.isPlaying && TestOutput.starts == beforePause)
        steps.toggle()
        try await wait { steps.playback.isPlaying }
        steps.step(1)
        steps.routeChanged()
        try await wait { steps.selection == song && steps.playback.loaded }
        precondition(!steps.playback.isPlaying && TestOutput.starts == beforePause + 1)
        steps.songs = [OwnedSong(id: String(repeating: "f", count: 64), title: "Missing", artist: "", album: "", ext: "flac"), song]
        steps.step(-1)
        try await wait { !steps.busy }
        precondition(steps.selection == song && steps.playback.loaded && !steps.message.isEmpty)
        steps.close(disconnect: true)
        TestOutput.studio = false
        TestOutput.starts = 1
        let worker = FileTransport()
        var failed = false
        var opened = false
        worker.notify = { event in
            if case .error = event { failed = true }
            if case .state(let state) = event { opened = state.loaded }
        }
        worker.send(.open(first, owned: values.tone(.sony), gain: -4))
        try await wait { opened }
        worker.send(.open(folder.appendingPathComponent("missing.wav"), owned: PhoneTone()))
        try await wait { failed }
        precondition(!opened)
        worker.send(.setPlaying(true))
        try await Task.sleep(for: .milliseconds(80))
        precondition(TestOutput.starts == 1)
        TestOutput.studio = true
        try await playerTests(mac, song, folder)
        try await stress(mac, song, folder)
        var route = AudioRoute(id: 1, key: "test", title: "Test", rate: 48000, headphones: true)
        let tap = FakeTap()
        let model = AudioModel(stream: tap, current: { route }, inbox: LocalInbox(home: folder), login: localLogin, broadcastPort: 0)
        defer { model.shutdown() }
        model.edit(Tone(preset: .sony))
        model.remember(model.revision)
        model.togglePower()
        try await wait { model.failure != nil }
        model.restoreLibrary()
        try await wait { model.deck.client != nil && !model.stopping }
        precondition(model.failure != nil)
        let importRoot = folder.appendingPathComponent("isolated-import")
        let script = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Server/library.py")
        let mixed = folder.appendingPathComponent("mixed", isDirectory: true)
        try FileManager.default.createDirectory(at: mixed, withIntermediateDirectories: true)
        let valid = mixed.appendingPathComponent("import.WAV")
        try FileManager.default.copyItem(at: first, to: valid)
        try Data().write(to: mixed.appendingPathComponent("unsupported.txt"))
        try Data().write(to: mixed.appendingPathComponent("cover.jpg"))
        try FileManager.default.createDirectory(at: mixed.appendingPathComponent("nested"), withIntermediateDirectories: false)
        let scan = LibraryImport.scan([valid, mixed, folder.appendingPathComponent("missing.wav")])
        precondition(scan.0 == [valid.standardizedFileURL] && scan.1 == 1 && scan.2 == 1)
        precondition(LibraryImport.run(script, first, root: importRoot) == song.id)
        precondition(LibraryImport.run(script, mixed.appendingPathComponent("unsupported.txt"), root: importRoot) == nil)
        print("PASS isolated importer command, mixed folder and rejected file")
        model.connectLibrary(url, " ", remember: true)
        precondition(model.deck.client != nil && model.deck.notice.contains("Enter"))
        model.disconnectLibrary()
        model.restoreLibrary()
        precondition(model.deck.client == nil)
        model.connectLibrary(padded, secret, remember: false)
        try await wait { model.deck.client != nil }
        func control(_ op: String, action: String? = nil, trackId: String? = nil,
                     paths: [String]? = nil, revision: String? = nil) throws -> LocalState {
            try model.handle(LocalCommand(op: op, revision: revision ?? model.revision,
                                          expires: 0, patch: nil, original: nil,
                                          action: action, trackId: trackId, paths: paths))
        }
        func reject(_ op: String, action: String? = nil, trackId: String? = nil, paths: [String]? = nil) throws {
            let revision = model.revision
            do {
                _ = try control(op, action: action, trackId: trackId, paths: paths)
                fatalError("invalid command accepted")
            } catch is ControlError {}
            precondition(model.revision == revision)
        }
        let root = folder.appendingPathComponent("control-import")
        model.isolatedImport = (script, root)
        let localAPI = model.deck.client
        model.deck.client = trap
        try reject("library_import", paths: [valid.path])
        model.deck.client = localAPI
        for paths in [[], ["relative.wav"], [valid.path + ".txt"], ["/bad\0.wav"],
                      Array(repeating: valid.path, count: 129)] {
            try reject("library_import", paths: paths)
        }
        precondition(LibraryImport.scan([mixed], filesOnly: true).0.isEmpty)
        try reject("playback", action: "prev")
        try reject("playback", action: "play", trackId: "unknown")
        try reject("playback", action: "next", trackId: song.id)
        model.deck.saving = true
        try reject("playback", action: "play")
        model.deck.saving = false
        let queued = try control("library_import", paths: [valid.path])
        precondition(queued.importing == true)
        try reject("library_import", paths: [valid.path])
        try await wait { !model.deck.importing }
        precondition(model.deck.importStatus.hasPrefix("Processed 1"))
        precondition(FileManager.default.fileExists(atPath: model.isolatedImport!.root.appendingPathComponent(song.id).path))
        model.deck.importStatus = ""
        let afterImport = try control("status")
        precondition(afterImport.importOutcome == .succeeded)
        precondition(afterImport.importStatus?.hasPrefix("Processed 1") == true)
        precondition(model.revision != queued.revision)
        let alias = folder.appendingPathComponent("control-link.wav")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: valid)
        precondition(LibraryImport.scan([alias], filesOnly: true).0.isEmpty)
        _ = try control("library_import", paths: [valid.path])
        model.deck.client = nil
        try await wait { !model.deck.importing }
        let interrupted = try control("status")
        precondition(interrupted.importOutcome == .unverified)
        model.deck.client = localAPI
        _ = try control("playback", action: "play")
        _ = try control("playback", action: "pause")
        try await wait { !model.inLibrary && !model.stopping && !model.deck.draining }
        let cancelledPlayback = try control("status")
        precondition(cancelledPlayback.playbackFailed == false)
        let staleControl = model.revision
        let firstID = model.deck.catalog[0].song!.id
        let selected = try control("playback", action: "play", trackId: firstID)
        precondition(selected.trackId == firstID)
        try await wait { model.active }
        do {
            _ = try control("playback", action: "pause", revision: staleControl)
            fatalError("stale playback accepted")
        } catch is ControlError {}
        let paused = try control("playback", action: "pause")
        precondition(paused.source == "System")
        try await wait { !model.deck.state.isPlaying && !model.deck.draining && !model.stopping }
        try model.setBroadcast(true)
        try await wait { model.broadcast.running }
        model.broadcast.mute(true)
        try reject("playback", action: "play")
        precondition(model.broadcast.muted)
        try model.setBroadcast(false)
        for (action, index) in [("play", 0), ("next", 1), ("prev", 0)] {
            _ = try control("playback", action: action)
            try await wait { model.deck.index == index && model.active && !model.deck.draining }
        }
        let replayWorker = model.deck.worker
        replayWorker?.notify?(.error("Synthetic playback failure"))
        try await wait { !model.inLibrary && !model.deck.draining && !model.stopping }
        let failedPlayback = try control("status")
        precondition(failedPlayback.playbackFailed == true)
        _ = try control("playback", action: "play")
        try await wait { model.inLibrary && model.active }
        let replayed = try control("status")
        precondition(replayed.playbackFailed == false && model.deck.worker === replayWorker)
        print("PASS local import, track selection, stale rejection, pause, play, next and prev")
        for (index, entry) in model.deck.catalog.enumerated() where entry.title == "Fixture" {
            model.chooseTrack(index, play: true)
            try await wait { model.active }
            precondition(model.failure == nil && model.inLibrary)
            let worker = model.deck.worker
            let selectedID = model.deck.selected?.song?.id
            let catalog = model.deck.catalog.compactMap(\.song)
            precondition(model.refreshCatalog(Array(catalog.reversed()), mac))
            precondition(model.deck.selected?.song?.id == selectedID && model.deck.worker === worker)
            precondition(model.refreshCatalog(catalog, mac))
            model.edit(model.profile(.clarity))
            model.compare(true)
            let count = TestOutput.starts
            await worker?.drained()
            precondition(model.deck.state.isPlaying && model.deck.worker === worker && TestOutput.starts == count)
            guard let trackSession = model.blindSource, trackSession.library, trackSession.valid() else { exit(33) }
            model.toggleTrack()
            try await wait { model.playing && !model.deck.state.isPlaying }
            guard !trackSession.valid(), let systemSession = model.blindSource,
                  !systemSession.library, systemSession.valid() else { exit(34) }
            let wrongOutput = await trackSession.save(trackSession.base)
            guard !wrongOutput else { exit(35) }
            model.toggleTrack()
            try await wait { !model.playing && !model.desired && model.deck.state.isPlaying }
            let wrongTrack = await systemSession.save(systemSession.base)
            guard !wrongTrack, !systemSession.valid() else { exit(36) }
            print("PASS Tune by Ear follows System and Library, rejects stale saves both ways")
            precondition(model.deck.worker === worker)
            precondition(model.tone.preset == .clarity && model.bypass)
            model.compare(false)
            model.edit(model.profile(.sony))
            print("PASS automatic handoff both ways preserves worker and tuning")
            tap.fail = true
            model.toggleTrack()
            try await wait { model.failure != nil && !model.stopping }
            model.toggleTrack()
            try await wait { model.deck.state.isPlaying && model.failure == nil }
            precondition(model.deck.worker === worker)
            let target = entry.song?.ext == "wav" ? 12.5 : 0.6
            let starts = TestOutput.starts
            model.deck.worker?.send(.seek(target))
            try await wait { model.deck.state.position == target && model.active && TestOutput.starts > starts }
            model.sleep()
            try await wait { !model.active }
            model.wake()
            try await wait { model.playing && !model.stopping && !model.deck.draining }
            precondition(!model.deck.state.isPlaying)
        }
        let index = model.deck.catalog.firstIndex { $0.song?.id == song.id }!
        model.activateLibrary()
        model.chooseTrack(index, play: false)
        try await wait { model.deck.state.loaded }
        precondition(model.tone.bass == 4 && model.tone.preset == .sony)
        model.adjustGain(-8)
        model.undoPreview()
        precondition(model.deck.gain == -4)
        model.redoPreview()
        precondition(model.deck.gain == -8)
        model.restore()
        precondition(model.deck.gain == -4 && !model.modified)
        model.toggleTrack()
        try await wait { model.active }
        guard let priorCalibration = model.blindSource else { exit(32) }
        precondition(priorCalibration.valid() && priorCalibration.library)
        model.adjustGain(-9)
        let staleSave = await priorCalibration.save(priorCalibration.base)
        precondition(!staleSave && model.deck.gain == -9 && !model.deck.saving)
        let restore = LocalCommand(op: "restore", revision: model.revision,
            expires: Date().timeIntervalSince1970 + 4, patch: nil, original: nil)
        _ = try model.handle(restore)
        precondition(model.deck.gain == -4)
        model.undoPreview()
        precondition(model.deck.gain == -9)
        model.edit(model.profile(.flat))
        precondition(model.tone.preset == .sony)
        model.chooseTrack((index + 1) % model.deck.catalog.count, play: true)
        precondition(model.deck.index == index)
        let oldRoute = route
        route = AudioRoute(id: 2, key: "other", title: "Test speaker", rate: 48000, headphones: false)
        model.refreshRoute()
        try await wait { !model.active && !model.stopping }
        precondition(model.unsavedTrack && model.deck.gain == -9 && model.deck.pendingProfile == .flat)
        model.restore()
        try await wait { model.playing && !model.deck.draining }
        precondition(model.deck.pendingProfile == nil && model.tone.preset == .flat)
        route = oldRoute
        model.refreshRoute()
        try await wait { !model.stopping && !model.deck.draining }
        model.activateLibrary()
        try await wait { !model.stopping }
        model.edit(model.profile(.sony))
        model.compare(true)
        precondition(model.bypass)
        model.compare(false)
        var change = model.tone
        change.air = 2.25
        model.edit(change)
        model.adjustGain(-6)
        model.remember(model.revision)
        try await wait { !model.deck.saving }
        let readback = try await phone.record(song)
        precondition(readback.presets["sony"]?.values.air == 2.25 && readback.presets["sony"]?.values.gain == -6 && !model.modified)
        let other = readback.presets["sony"]!
        _ = try await phone.record(song, saving: (.sony, other.revision, other.values))
        change.bass = 1
        model.edit(change)
        model.remember(model.revision)
        try await wait { !model.deck.saving }
        precondition(model.modified && model.deck.notice.contains("elsewhere"))
        let draft = model.tone
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        model.toggleTrack()
        try await wait { model.playing }
        precondition(model.parkedDraft)
        model.chooseTrack((index + 1) % model.deck.catalog.count, play: true)
        precondition(model.deck.index == index)
        model.toggleTrack()
        try await wait { model.deck.state.isPlaying }
        precondition(model.inLibrary && model.unsavedTrack && model.tone == draft && !model.desired)
        model.restore()
        model.toggleTrack()
        try await wait { model.playing }
        precondition(model.tone == Tone(preset: .sony))
        print("PASS Studio offline C11 Range playback, seeks, sync and conflict")
        print("PASS shared Apple sync, stale edit and verified cache")
    }
}
