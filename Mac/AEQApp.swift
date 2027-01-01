import AppKit
import SwiftUI

@main
enum Entry {
    @MainActor static func main() throws {
        // Headless local diagnostics test the local file only, ignoring any saved remote override.
        if CommandLine.arguments.dropFirst() == ["--check-local-library"] {
            Task {
                guard let pair = LibraryLogin().local() else { print("Check local token file and permissions"); exit(1) }
                do {
                    let api = try LibraryClient(address: pair.0, token: pair.1)
                    try await api.verifyLocalServer()
                    let songs = try await api.list()
                    print("Library connected: \(songs.count) tracks")
                    if let first = songs.first {
                        print((try? await api.cover(first)) == nil ? "First cover unavailable" : "Artwork decoded")
                    }
                    exit(0)
                } catch { print(LibraryClient.message(error)); exit(1) }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--qa") {
            #if DEBUG
            try Verification.run()
            return
            #else
            exit(64)
            #endif
        }
        AEQApp.main()
    }
}

struct AEQApp: App {
    @StateObject private var model = AudioModel()

    var body: some Scene {
        Window("AEQ", id: "studio") {
            Studio(model: model)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    guard url.scheme == "aeq" else { return }
                    NSApp.activate()
                    model.drainWidgetCommands()
                }
        }
        .handlesExternalEvents(matching: ["*"])
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 940, height: 568)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Add Tracks…") { model.pickMusic() }
                    .keyboardShortcut("o")
                    .disabled(model.deck.importing || model.deck.client?.localImporter != true)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo tuning") { model.undoPreview() }
                    .keyboardShortcut("z").disabled(model.undoState == nil)
                Button("Redo tuning") { model.redoPreview() }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
            CommandMenu("Audio") {
                Button(model.isEnhancedOn ? "Turn Enhancement Off" : "Turn Enhancement On") {
                    model.toggleEnhancementSwitch()
                }
                .keyboardShortcut("b")
            }
        }

        MenuBarExtra {
            AudioMenu(model: model)
        } label: {
            Image("AEQMark").renderingMode(.template)
                .opacity(model.playing || (model.inLibrary && model.deck.state.isPlaying) ? 1 : 0.65)
                .accessibilityLabel("AEQ")
        }.menuBarExtraStyle(.window)
    }
}

struct AudioMenu: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var model: AudioModel
    var renderMode: GlassRenderMode = .liveWindow

    var body: some View {
        VStack(spacing: 12) {
            // Row 1: Identical Mini-Player hero as floating Compact bar (album art + metadata/waveform + transport)
            HStack(spacing: 10) {
                MiniPlayerArtwork(model: model, side: 50, cornerRadius: 10)
                MiniPlayerTrackMeta(model: model, animateLive: renderMode == .liveWindow)
                MiniPlayerTransport(model: model)
            }

            CaptureFailure(model: model)

            // Row 2: Unified controls (headphone pill + warm champagne On switch + Stream)
            HStack(spacing: 7) {
                HeadphoneProfilePill(model: model, compact: true)
                EnhancementSwitch(model: model)
                Spacer(minLength: 4)
                StreamButton(model: model, allowPopover: renderMode == .liveWindow)
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.75)

            // Row 3: Razor-clean utility footer
            HStack {
                Button {
                    openWindow(id: "studio")
                    NSApp.activate()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(champagne.opacity(0.9))
                        Text("Open AEQ")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                }
                Spacer()
                Button("Quit AEQ") { NSApplication.shared.terminate(nil) }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(silver)
                    .keyboardShortcut("q")
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(width: 400)
        .obsidian()
    }
}
