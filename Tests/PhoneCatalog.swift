import Foundation
import SwiftUI

// LIBRARY_TEST renders a real first PCM block through the shared DSP but
// never activates AVAudioEngine. Read back the tone used by that render.
let ice = Color.blue
enum TestOutput {
    static var route = PhoneRoute(identity: "test", label: "Test", wired: true)
    static var starts: [PhoneTone] = []
    static func started(_ tone: PhoneTone, _ gain: Double) { starts.append(tone) }
}

@main
@MainActor
enum PhoneCatalog {
    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<500 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadUnknown)
    }

    static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        let player = OwnedPlayer(cache: URL(fileURLWithPath: env["CACHE"]!))
        let session = LibrarySession()
        session.observe(player)
        player.connect(env["URL"]!, env["TOKEN"]!, remember: false)
        try await wait { player.connected }
        let a = player.songs[0], b = player.songs[1]
        session.choose(a, player: player)
        try await Task.sleep(for: .milliseconds(80))
        precondition(player.busy)
        session.cancelStart()
        try await wait { player.playback.loaded }
        precondition(!player.playback.isPlaying && TestOutput.starts.isEmpty)
        player.values.bass = 2.75
        player.tune()
        session.keepDraft(player)
        player.change(.flat)
        precondition(session.canRestore(player))
        let previous = TestOutput.route
        TestOutput.route = PhoneRoute(identity: "headset", label: "Other", wired: true)
        precondition(!session.canRestore(player))
        TestOutput.route = previous
        session.restoreDraft(player)
        precondition(player.values.bass == 2.75 && player.dirty)
        session.keepDraft(player)
        player.save()
        try await wait { !player.busy }
        precondition(!player.dirty && !session.canRestore(player))
        session.compare(player)
        session.toggle(player)
        try await wait { player.playback.isPlaying }
        precondition(TestOutput.starts.last?.bypass == true && TestOutput.starts.last?.bass == 2.75)
        player.pause()
        try await wait { !player.playback.isPlaying }
        session.compare(player)
        session.toggle(player)
        try await wait { player.playback.isPlaying }
        precondition(TestOutput.starts.last?.bypass == false)
        player.values.air = 0.75
        session.choose(b, player: player)
        session.cancelStart()
        player.syncOutput("changed", active: .deep)
        precondition(player.pendingProfile == .deep)
        try await wait { player.selection == b && player.playback.loaded }
        precondition(player.pendingProfile == nil && player.profile == .deep)
        precondition(!player.playback.isPlaying && TestOutput.starts.count == 2)
        player.close(disconnect: true)
        print("PASS delayed start cancellation, DSP bypass on resume, draft values and invalidation, pending route")
    }
}
