import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import PatchyRemoteKit
import SwiftUI

/// Settings › Remote: turn Patchy Remote on, pair an iPhone or iPad, see and unpair devices.
struct RemoteSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showDetails = false

    var body: some View {
        let host = model.remote
        Form {
            Section {
                Toggle("Allow Patchy Remote", isOn: Binding(get: { host.enabled }, set: { host.setEnabled($0) }))
                RemoteNote("Control this Mac’s server and sites from Patchy Remote on your iPhone or iPad. Only devices you pair here can connect, and only while this is on.")
                if host.enabled, let problem = host.problem {
                    RemoteNote(verbatim: problem)
                }
            }

            if host.enabled {
                if let request = host.pairingRequest {
                    Section {
                        PairingRequestView(request: request)
                    }
                } else if let invite = host.invite {
                    Section {
                        InviteView(invite: invite)
                    }
                } else {
                    Section {
                        Button("Pair iPhone or iPad…") { host.startPairing() }
                            .disabled(host.port == nil)
                    }
                }
            }

            Section("Paired Devices") {
                if host.devices.isEmpty {
                    RemoteNote("No iPhone or iPad is paired yet.")
                } else {
                    ForEach(host.devices.sorted { $0.pairedAt < $1.pairedAt }) { device in
                        PairedDeviceRow(device: device, connected: host.connected.contains(device.deviceID))
                    }
                }
            }

            if host.enabled, let port = host.port {
                Section {
                    Button(showDetails ? "Hide Details" : "Show Details") { showDetails.toggle() }
                        .buttonStyle(.link)
                    if showDetails {
                        AwayAddresses(port: port)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct RemoteNote: View {
    private let text: Text

    init(_ key: LocalizedStringKey) { text = Text(key) }
    init(verbatim string: String) { text = Text(verbatim: string) }

    var body: some View {
        text
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct InviteView: View {
    @Environment(AppModel.self) private var model
    let invite: RemotePairingInvite
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            if let image = QRCode.image(for: invite.encoded) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .padding(8)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(Text("Pairing code"))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Open Patchy Remote on your iPhone or iPad, tap Pair with Patchy UI, and scan this code.")
                    .fixedSize(horizontal: false, vertical: true)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    RemoteNote("This code works for \(Self.remaining(until: invite.expiresAt, now: context.date)) and pairs one device.")
                }
                HStack(spacing: 8) {
                    Button(copied ? "Copied" : "Copy Code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(invite.encoded, forType: .string)
                        copied = true
                    }
                    .help(String(localized: "To paste it into Patchy Remote instead of scanning it.", comment: "Settings › Remote: tooltip on the Copy Code button."))
                    Button("Cancel", role: .cancel) { model.remote.cancelPairing() }
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// Minutes and seconds left, such as 4:05.
    static func remaining(until date: Date, now: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct PairingRequestView: View {
    @Environment(AppModel.self) private var model
    let request: RemoteHost.PairingRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(RemotePairingCopy.title(request.name)).fontWeight(.medium)
            RemoteNote(verbatim: RemotePairingCopy.message)
            HStack(spacing: 8) {
                Spacer()
                Button("Don’t Pair", role: .cancel) { model.remote.answerPairing(false) }
                Button("Pair") { model.remote.answerPairing(true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct PairedDeviceRow: View {
    @Environment(AppModel.self) private var model
    let device: RemotePairedDevice
    let connected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone")
                .foregroundStyle(Theme.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: device.name)
                Group {
                    if connected {
                        Text("Connected now", comment: "Settings › Remote: a paired device that's connected.")
                    } else if let seen = device.lastSeen {
                        Text("Last seen \(seen, format: .relative(presentation: .named))", comment: "Settings › Remote: when a paired device last connected. The placeholder is a time such as “2 hours ago”.")
                    } else {
                        Text("Not connected yet", comment: "Settings › Remote: a paired device that never connected.")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            Button("Unpair") { model.remote.unpair(device.deviceID) }
        }
    }
}

private struct AwayAddresses: View {
    let port: UInt16

    var body: some View {
        let addresses = RemoteAddresses.current()
        VStack(alignment: .leading, spacing: 6) {
            RemoteNote("Away from home, Patchy Remote can also reach this Mac at these addresses, for example over Tailscale. The pairing code includes them.")
            if addresses.isEmpty {
                RemoteNote("This Mac has no other addresses right now.")
            } else {
                ForEach(addresses, id: \.self) { address in
                    let host = address.host.contains(":") ? "[\(address.host)]" : address.host
                    Text(verbatim: address.isTailscale ? "\(host):\(port)  (Tailscale)" : "\(host):\(port)")
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        // Addresses read left to right in every language.
        .environment(\.layoutDirection, .leftToRight)
    }
}

enum RemotePairingCopy {
    static func title(_ name: String) -> String {
        String(localized: "\(name) wants to control Patchy UI", comment: "Pairing request from Patchy Remote. The placeholder is the name of an iPhone or iPad.")
    }

    static var message: String {
        String(localized: "Pair it only if it’s yours. It can then start and stop the server, and add, remove and share sites.", comment: "Pairing request from Patchy Remote.")
    }
}

enum QRCode {
    /// A crisp QR code for `text`, one pixel per module; show it with `.interpolation(.none)`.
    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}

/// The main window's copy of the pairing request, so someone at the Mac sees it wherever they are.
struct RemotePairingAlert: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let request = model.remote.pairingRequest
        content.alert(Text(verbatim: request.map { RemotePairingCopy.title($0.name) } ?? ""),
                      // SwiftUI closes an alert before running the clicked button, so closing
                      // mustn't answer; each button does.
                      isPresented: Binding(get: { model.remote.pairingRequest != nil }, set: { _ in })) {
            Button("Don’t Pair", role: .cancel) { model.remote.answerPairing(false) }
            Button("Pair") { model.remote.answerPairing(true) }
        } message: {
            Text(verbatim: RemotePairingCopy.message)
        }
    }
}
