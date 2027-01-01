import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private typealias Listening = ListeningActivity.ContentState

private extension Listening {
    var accent: Color {
        switch phase {
        case .reconnecting: return Color(red: 0.98, green: 0.70, blue: 0.42)
        case .live, .playing: return Color(red: 0.953, green: 0.875, blue: 0.757)
        default: return Color(red: 0.914, green: 0.812, blue: 0.651)
        }
    }

    var description: String {
        [title, subtitle, phase.rawValue].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var detail: String {
        phase == .reconnecting || phase == .buffering ? phase.rawValue : subtitle
    }
}

private struct Signal: View {
    let state: Listening
    var size: CGFloat = 15

    var body: some View {
        let paused = state.phase == .paused
        let connecting = state.phase == .buffering || state.phase == .reconnecting
        let icon = Image(systemName: state.statusIcon)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(paused ? state.accent.opacity(0.45) : state.accent)
        Group {
            if connecting {
                icon
                    .symbolEffect(.pulse, options: .repeating, isActive: true)
            } else {
                icon
                    .symbolEffect(
                        .variableColor.iterative.dimInactiveLayers.nonReversing,
                        options: .repeating,
                        isActive: state.isPlaying
                    )
            }
        }
        .accessibilityLabel(state.description)
    }
}

private extension Listening {
    var sleeve: String {
        switch source {
        case .system: return "AEQ Stream"
        case .library, .local: return title
        }
    }
}

private struct ActivityArt: View {
    let state: Listening
    let size: CGFloat
    var body: some View {
        Group {
            if let data = state.thumbnail, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                RecordArt(seed: state.sleeve, size: size)
            }
        }.frame(width: size, height: size).clipShape(.rect(cornerRadius: size * 0.21)).accessibilityHidden(true)
    }
}

private struct Timeline: View {
    let state: Listening
    private func time(_ seconds: Double) -> String {
        let value = Int(seconds)
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    var body: some View {
        HStack(spacing: 7) {
            if let start = state.started {
                let interval = start...start.addingTimeInterval(state.duration)
                Text(timerInterval: interval, countsDown: false, showsHours: false)
                    .frame(width: 46, alignment: .leading)
                ProgressView(timerInterval: interval, countsDown: false) {
                    EmptyView()
                } currentValueLabel: { EmptyView() }
            } else {
                Text(time(state.position)).frame(width: 46, alignment: .leading)
                ProgressView(value: min(state.position, state.duration), total: state.duration)
            }
            Text(time(state.duration)).frame(width: 46, alignment: .trailing)
        }.font(.caption2.weight(.medium).monospacedDigit()).foregroundStyle(.white.opacity(0.75))
            .lineLimit(1).minimumScaleFactor(0.85).frame(height: 14)
    }
}

private struct PlayerButton: View {
    let action: PlayerIntent.Action
    let session: String
    let symbol: String
    let name: String
    var body: some View {
        Button(intent: PlayerIntent(action, session: session)) {
            Image(systemName: symbol).font(.system(size: 21, weight: .semibold))
                .frame(width: 44, height: 44).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(name)
    }
}

private struct ProfileSwitch: View {
    let profile: Reference
    let session: String

    private func step(backward: Bool) -> some View {
        let target = backward ? profile.previous : profile.next
        return Button(intent: ProfileIntent(profile, session: session, backward: backward)) {
            Image(systemName: backward ? "chevron.left" : "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 46, height: 44, alignment: backward ? .leading : .trailing)
                .padding(.horizontal, 10).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("Preset " + profile.fullName + (backward ? ", previous" : ", next"))
            .accessibilityHint("Switch to " + target.fullName)
    }

    var body: some View {
        HStack(spacing: 0) {
            step(backward: true)
            step(backward: false)
        }
        .overlay {
            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    Image(systemName: "headphones").font(.system(size: 11, weight: .medium))
                    Text(profile.name).font(.system(size: 13, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                HStack(spacing: 4) {
                    ForEach(Reference.allCases, id: \.self) { item in
                        Capsule().fill(.white.opacity(item == profile ? 0.9 : 0.3))
                            .frame(width: item == profile ? 12 : 4, height: 4)
                    }
                }
            }.frame(width: 88).allowsHitTesting(false).accessibilityHidden(true)
        }
        .foregroundStyle(Color(red: 0.953, green: 0.875, blue: 0.757))
        .background(.white.opacity(0.10), in: Capsule())
    }
}

private struct MiniPlayer: View {
    let state: Listening
    let session: String
    var showWaveform: Bool = false

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 9) {
                ActivityArt(state: state, size: state.profile == nil ? 44 : 32)
                    .overlay(alignment: .bottomTrailing) {
                        Image("AEQMark").resizable().scaledToFit().frame(width: 13, height: 12)
                            .foregroundStyle(state.accent).padding(4).background(.black, in: Circle()).offset(x: 4, y: 3)
                            .accessibilityHidden(true)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.subheadline.bold()).lineLimit(1)
                    Text(state.detail).font(.caption).foregroundStyle(.white.opacity(0.76)).lineLimit(1)
                }.accessibilityElement(children: .ignore).accessibilityLabel(state.description)
                Spacer(minLength: 0)
                if showWaveform {
                    Signal(state: state, size: 15)
                        .padding(.trailing, 2)
                }
                if let profile = state.profile {
                    ProfileSwitch(profile: profile, session: session)
                }
                if !state.canSeek { playPause }
            }
            if state.canSeek {
                Timeline(state: state).tint(state.accent).padding(.top, 3)
                HStack(spacing: 32) {
                    PlayerButton(action: .back, session: session, symbol: "gobackward.15", name: "Back 15 seconds")
                        .disabled(state.started == nil && state.position <= 0)
                    playPause
                    PlayerButton(action: .forward, session: session, symbol: "goforward.15", name: "Forward 15 seconds")
                        .disabled(state.started == nil && state.position >= state.duration)
                }
            }
        }.foregroundStyle(.white)
    }

    private var playPause: some View {
        let paused = state.phase == .paused
        return PlayerButton(action: paused ? .play : .pause, session: session,
                            symbol: paused ? "play.fill" : "pause.fill", name: paused ? "Play" : "Pause")
            .foregroundStyle(Color(red: 0.095, green: 0.090, blue: 0.115))
            .background { Circle().fill(Color(red: 0.953, green: 0.875, blue: 0.757)).frame(width: 42, height: 42) }
    }
}

@main
struct ListeningWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivity.self) { context in
            MiniPlayer(state: context.state, session: context.activityID, showWaveform: true)
                .padding(.horizontal, 18).padding(.vertical, 14)
                .activityBackgroundTint(Color(red: 0.075, green: 0.080, blue: 0.112))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("AEQ", image: "AEQMark").font(.caption.bold())
                        .foregroundStyle(Color(red: 0.953, green: 0.875, blue: 0.757)).padding(.leading, 10)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 5) {
                        Signal(state: state, size: 12)
                        Text(state.phase.rawValue)
                            .font(.caption.weight(.semibold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .frame(minWidth: 88, alignment: .trailing)
                    .frame(height: 17)
                    .foregroundStyle(state.phase == .paused ? state.accent.opacity(0.65) : state.accent)
                    .padding(.trailing, 10)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    MiniPlayer(state: state, session: context.activityID, showWaveform: false)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                ActivityArt(state: state, size: 22)
            } compactTrailing: {
                Signal(state: state)
            } minimal: {
                Signal(state: state)
            }.keylineTint(state.accent)
        }
    }
}
