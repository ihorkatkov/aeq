import CoreImage.CIFilterBuiltins
import SwiftUI
import SystemConfiguration

struct StreamPanel: View {
    @ObservedObject var model: AudioModel
    @ObservedObject var server: Broadcast
    @State private var lan = false
    @State private var problem = ""
    @State private var copied = ""

    private var starting: Bool { server.enabled && !server.running }
    private var usesLAN: Bool { server.enabled ? server.lan : lan }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.title2).foregroundStyle(ice)
                Text("AEQ Stream").font(.title2.bold())
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(server.running ? Color.mint : silver).frame(width: 7, height: 7)
                    Text(server.running ? "Sharing" : starting ? "Starting" : "Off")
                        .font(.callout.weight(.medium))
                }.padding(.horizontal, 12).frame(height: 27).glass(14)
            }
            Text("Paired phones can hear all captured Mac audio and change your tuning. Stop Spotify before stopping AEQ or sharing to avoid speaker playback.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(silver)

            if server.running {
                output
                pairing
            } else {
                if server.muted {
                    Button("Release retained speaker mute") {
                        server.mute(false)
                        model.broadcastChanged()
                    }.buttonStyle(Press())
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Allow LAN discovery and access", isOn: $lan)
                        .toggleStyle(.switch).disabled(starting)
                    Text("Leave off for HTTPS tunnels. LAN uses unencrypted HTTP. Enable it only on trusted Wi-Fi.")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(silver)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16).glass()
            }
            if let error = server.error ?? (problem.isEmpty ? nil : problem) {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            HStack {
                Label(usesLAN ? "LAN · port \(String(Broadcast.port))" : "127.0.0.1:\(String(Broadcast.port))",
                      systemImage: usesLAN ? "wifi" : "lock")
                    .font(.callout.monospacedDigit()).foregroundStyle(silver)
                Spacer()
                Button(server.enabled ? "Stop sharing" : "Start sharing") {
                    do {
                        problem = ""
                        try model.setBroadcast(!server.enabled, lan: lan)
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(Press(bright: !server.enabled, accent: ice))
            }
        }
        .padding(24).frame(width: 464).obsidian()
        .onChange(of: server.running) { _, _ in copied = "" }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Mute Mac speakers while streaming", isOn: Binding(
                get: { model.playing && server.muted },
                set: { value in
                    do {
                        _ = try model.handle(LocalCommand(op: "mute", revision: model.revision,
                                                            expires: 0, patch: nil, original: value))
                        problem = ""
                    } catch { problem = "Mute unavailable. Check the Mac output and try again." }
                }))
            .toggleStyle(.switch).disabled(!model.playing)
            if !model.playing {
                Text("Capture stopped. Speakers are not muted. Turn enhancement on before playing Spotify.").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.rate > 192000 {
                Text("Select an output at 192 kHz or below.").foregroundStyle(.orange)
            } else {
                Text(model.tone.preset.fullName + "  ·  " + (model.isEnhancedOn ? "Enhanced" : "Bypass"))
                    .font(.callout).foregroundStyle(silver)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).glass()
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Pair iPhone", systemImage: "iphone").font(.headline)
            TextField("HTTPS tunnel URL", text: $server.tunnelUrl)
                .textFieldStyle(.plain).padding(10).background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
                .onChange(of: server.tunnelUrl) { _, _ in copied = "" }
            if let payload = pairingLink {
                Invitation(payload: payload, copied: copied) { tokenOnly in
                    copySecret(tokenOnly ? server.token : payload)
                    copied = tokenOnly ? "Token" : "Link"
                }
            } else if server.tunnelUrl.isEmpty {
                Text("Paste the HTTPS address from Tools/aeq-tunnel.sh to create your private QR code.")
                    .foregroundStyle(silver).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Use an HTTPS address without a password, query or fragment.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).glass()
    }

    private func copySecret(_ value: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.setString(value, forType: .string)
        let change = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = "" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if board.changeCount == change { board.clearContents() }
        }
    }

    private var pairingLink: String? {
        server.pairingLink
    }
}

/// Keep pairing data out of accessibility labels, logs and QA screenshots.
struct Invitation: View {
    let payload: String
    let copied: String
    let copy: (Bool) -> Void

    var body: some View {
        HStack(spacing: 16) {
            if let code = Self.qr(payload) {
                Image(nsImage: code).interpolation(.none).resizable().frame(width: 160, height: 160)
                    .padding(13).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Private pairing QR code")
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Scan with iPhone Camera. Keep this code private.")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(silver)
                Button(copied == "Link" ? "Link copied" : "Copy pairing link") { copy(false) }
                Button(copied == "Token" ? "Token copied" : "Copy token") { copy(true) }
            }.buttonStyle(Press())
        }
    }

    private static let context = CIContext()

    static func qr(_ payload: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        guard let image = filter.outputImage else { return nil }
        // Scale whole modules before handing them to SwiftUI. Otherwise the
        // small CIImage representation can blur at Retina backing scale.
        let enlarged = image.samplingNearest().transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let raster = context.createCGImage(enlarged, from: enlarged.extent) else { return nil }
        return NSImage(cgImage: raster, size: NSSize(width: 160, height: 160))
    }
}
