import AVFoundation
import PatchyRemoteKit
import SwiftUI
import VisionKit

/// First run: what Patchy Remote is, then pairing.
struct WelcomeView: View {
    var body: some View {
        PairingView(isSheet: false)
    }
}

/// Pairing with a Mac: scan the code Patchy UI shows (or paste its text), then wait for a click on Pair.
struct PairingView: View {
    @Environment(RemoteStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let isSheet: Bool
    @State private var scanning = false
    @State private var pasting = false
    @State private var pasted = ""
    @State private var pairTask: Task<Void, Never>?
    @State private var codeProblem: String?

    var body: some View {
        Group {
            switch store.pairing {
            case .idle:
                intro
            case .waiting(let macName):
                waiting(macName)
            case .failed(let reason):
                failed(reason)
            }
        }
        .navigationTitle(isSheet ? Text("Pair with a Mac") : Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSheet {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel(); dismiss() }
                }
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            ScannerSheet { text in
                scanning = false
                use(text)
            }
        }
        .sheet(isPresented: $pasting) { pasteSheet }
        .onAppear {
            if store.isDemo, UserDefaults.standard.string(forKey: "PatchyRemoteDemoScreen") == "paste" { pasting = true }
        }
    }

    private var intro: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 44, weight: .regular))
                        .foregroundStyle(.tint)
                    Text(isSheet ? "Pair another Mac" : "Patchy Remote")
                        .font(.largeTitle.weight(.bold))
                    Text("See your local sites from this device, start and stop the server, share a site, and add new ones, all on the Mac where Patchy UI runs.")
                        .font(.body)
                        .foregroundStyle(RemoteTheme.secondaryText)
                }

                VStack(alignment: .leading, spacing: 14) {
                    step(1, "On your Mac, open Patchy UI, then Settings › Remote, and turn on Allow Patchy Remote.")
                    step(2, "Click Pair iPhone or iPad… to show a pairing code.")
                    step(3, "Scan the code here, then click Pair on your Mac.")
                }
                .padding(18)
                .background(RemoteTheme.row, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if let codeProblem {
                    Label { Text(verbatim: codeProblem) } icon: { HealthGlyph(kind: .error, size: 16) }
                        .font(.subheadline)
                }

                VStack(spacing: 12) {
                    Button {
                        codeProblem = nil
                        guard store.mayChange() else { return }
                        scanning = true
                    } label: {
                        Label("Pair with Patchy UI", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.remoteProminent)
                    Button {
                        codeProblem = nil
                        guard store.mayChange() else { return }
                        pasted = ""
                        pasting = true
                    } label: {
                        Label("Paste Code", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.remoteBordered)
                    if !isSheet {
                        Button {
                            store.startSample()
                        } label: {
                            Label("Explore with a Sample Mac", systemImage: "sparkles.rectangle.stack").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                        .tint(RemoteTheme.link)
                        .frame(minHeight: 44)
                        Text("No Mac nearby? Try every screen with made-up sites. Nothing is sent anywhere.")
                            .font(.footnote)
                            .foregroundStyle(RemoteTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                }
                .controlSize(.large)

                if !isSheet {
                    Text("Free for 7 days, then one payment of \(store.entitlement.unlockProduct?.displayPrice ?? "US$9.99") to keep pairing and making changes. No subscription.")
                        .font(.footnote)
                        .foregroundStyle(RemoteTheme.secondaryText)
                }
                Text("Your Mac and this device talk directly, over your Wi‑Fi or a VPN such as Tailscale. Nothing goes through our servers, and this device never sees your Mac password.")
                    .font(.footnote)
                    .foregroundStyle(RemoteTheme.secondaryText)
            }
            .padding(24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(RemoteTheme.background)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(.tint))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func waiting(_ macName: String) -> some View {
        VStack(spacing: 18) {
            ProgressView().controlSize(.large)
            Text("Waiting for you to click Pair on your Mac…")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(verbatim: String(localized: "\(macName) is asking whether to let this device control Patchy UI. Click Pair there."))
                .foregroundStyle(RemoteTheme.secondaryText)
                .multilineTextAlignment(.center)
            if !isSheet {
                Button("Cancel") { cancel() }
                    .buttonStyle(.remoteBordered)
                    .padding(.top, 6)
            }
        }
        .padding(32)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RemoteTheme.background)
    }

    private func failed(_ reason: String) -> some View {
        ContentUnavailableView {
            Label("Couldn’t pair", systemImage: "exclamationmark.triangle")
        } description: {
            Text(verbatim: reason)
        } actions: {
            Button("Try Again") { store.cancelPairing() }
                .buttonStyle(.remoteProminent)
        }
    }

    private var pasteSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("PATCHYREMOTE1:…", text: $pasted, axis: .vertical)
                        .lineLimit(3...6)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { pasted = first }
                    }
                } footer: {
                    Text("In Patchy UI’s Settings › Remote, click Pair iPhone or iPad…, then Copy Code, and paste it here. The code works once, for five minutes.")
                }
.listRowBackground(RemoteTheme.sheetRow)
            }
            .themedList(sheet: true)
            .navigationTitle("Paste Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pasting = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pair") {
                        pasting = false
                        use(pasted)
                    }
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func use(_ text: String) {
        guard let invite = RemotePairingInvite(encoded: text) else {
            codeProblem = String(localized: "That isn’t a Patchy UI pairing code. On your Mac, open Settings › Remote and click Pair iPhone or iPad….")
            return
        }
        pairTask = Task {
            let paired = await store.pair(with: invite)
            if paired, isSheet { dismiss() }
        }
    }

    private func cancel() {
        pairTask?.cancel()
        pairTask = nil
        store.cancelPairing()
    }
}

// MARK: - Scanning

/// The camera, looking for the QR code. VisionKit's scanner where the device has it, else
/// AVFoundation's metadata reader; neither in the Simulator, which offers Paste Code instead.
struct ScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let found: (String) -> Void
    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                switch permission {
                case .authorized:
                    scanner
                case .notDetermined:
                    ProgressView().tint(.white)
                        .task {
                            _ = await AVCaptureDevice.requestAccess(for: .video)
                            permission = AVCaptureDevice.authorizationStatus(for: .video)
                        }
                default:
                    unavailable(String(localized: "Patchy Remote isn’t allowed to use the camera. Turn it on in Settings › Patchy, or use Paste Code."))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationTitle("Scan the Code on Your Mac")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder private var scanner: some View {
        if DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
            DataScannerRepresentable(found: found).ignoresSafeArea()
        } else if AVCaptureDevice.default(for: .video) != nil {
            MetadataScannerRepresentable(found: found).ignoresSafeArea()
        } else {
            unavailable(String(localized: "This device has no camera to scan with. Use Paste Code instead."))
        }
    }

    private func unavailable(_ text: String) -> some View {
        Text(verbatim: text)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(32)
    }
}

private struct DataScannerRepresentable: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                   qualityLevel: .balanced, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in items {
                if case .barcode(let code) = item, let text = code.payloadStringValue,
                   text.hasPrefix(RemotePairingInvite.prefix), !done {
                    done = true
                    scanner.stopScanning()
                    found(text)
                }
            }
        }
    }
}

private struct MetadataScannerRepresentable: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> MetadataScannerController {
        let controller = MetadataScannerController()
        controller.found = found
        return controller
    }

    func updateUIViewController(_ controller: MetadataScannerController, context: Context) {}
}

final class MetadataScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var found: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var done = false

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        self.preview = preview
        let session = session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = session
        DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !done else { return }
        for object in objects {
            if let code = object as? AVMetadataMachineReadableCodeObject, let text = code.stringValue,
               text.hasPrefix(RemotePairingInvite.prefix) {
                done = true
                found?(text)
                return
            }
        }
    }
}
