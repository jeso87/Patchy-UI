import Network
import Observation
import os
import PatchyRemoteKit
import Security
import SwiftUI
import WebKit

/// A site in an in-app browser, at its real address, through the Mac's preview proxy (see the design,
/// "Preview"). Only the Mac's site names go through the proxy; everything else loads as usual.
struct PreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let link: any MacLink
    let address: String
    @State private var browser = PreviewBrowser()

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                if let problem = browser.problem {
                    ContentUnavailableView {
                        Label("Can’t open this site", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(verbatim: problem)
                    } actions: {
                        Button("Try Again") { Task { await browser.start(link: link, address: address) } }
                            .buttonStyle(.remoteProminent)
                    }
                    .background(RemoteTheme.background)
                } else if let webView = browser.webView {
                    PreviewWebView(webView: webView)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if browser.isLoading, browser.problem == nil {
                    ProgressView(value: browser.progress)
                        .progressViewStyle(.linear)
                        .tint(RemoteTheme.accent)
                }
            }
            .navigationTitle(Text(verbatim: browser.host ?? address))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                // In the title's place, between Done and Share, as in Safari.
                ToolbarItem(placement: .principal) {
                    AddressBar(browser: browser)
                }
                ToolbarItem(placement: .primaryAction) {
                    if let url = browser.url, browser.problem == nil {
                        ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button { browser.webView?.goBack() } label: { Label("Back", systemImage: "chevron.backward") }
                        .disabled(!browser.canGoBack)
                    Button { browser.webView?.goForward() } label: { Label("Forward", systemImage: "chevron.forward") }
                        .disabled(!browser.canGoForward)
                    Spacer()
                    Button { browser.reload() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                        .disabled(browser.webView == nil)
                }
            }
        }
        .task { await browser.start(link: link, address: address) }
        .onDisappear { browser.stop() }
    }
}

/// The page's address; tap to type a page (`/contact`), another site (`blog.test/news`) or a full URL.
private struct AddressBar: View {
    let browser: PreviewBrowser
    @State private var text = ""
    @State private var refused = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: browser.isOnMac ? "lock.fill" : "globe")
                .font(.footnote)
                .foregroundStyle(RemoteTheme.secondaryText)
                .accessibilityHidden(true)
            TextField("Page or address", text: $text)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focused)
                .onSubmit(go)
                .accessibilityLabel("Address")
            if focused, !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(RemoteTheme.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .frame(minWidth: 160, idealWidth: 600, maxWidth: 600)
        .background(RemoteTheme.fieldBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(refused ? RemoteTheme.red : RemoteTheme.cardBorder, lineWidth: refused ? 1.5 : 0.5))
        .onAppear { text = PreviewAddress.display(browser.url) }
        .onChange(of: browser.url) { _, url in if !focused { text = PreviewAddress.display(url) } }
        .onChange(of: text) { _, _ in refused = false }
        .onChange(of: focused) { _, isFocused in
            // Leaving the field without going anywhere puts the page's address back.
            if !isFocused { text = PreviewAddress.display(browser.url); refused = false }
        }
    }

    private func go() {
        if browser.go(to: text) {
            focused = false
        } else {
            refused = true
            focused = true
        }
    }
}

private struct PreviewWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Owns the web view: its proxy, its trust in the Mac's local certificate authority, and the
/// navigation state the toolbar shows.
@MainActor
@Observable
final class PreviewBrowser: NSObject, WKNavigationDelegate {
    private(set) var webView: WKWebView?
    private(set) var problem: String?
    private(set) var url: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var progress = 0.0
    var host: String? { url?.host() }
    /// The page is one of the Mac's sites (served through the proxy), not the internet.
    var isOnMac: Bool { url?.host().map { siteHosts.contains($0.lowercased()) } ?? true }

    @ObservationIgnored private(set) var siteHosts: Set<String> = []
    @ObservationIgnored private var isDemo = false
    @ObservationIgnored private var root: SecCertificate?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var startURL: URL?
    /// Carries the browser's tunnels to the Mac; stopped when the preview closes.
    @ObservationIgnored private var relay: PreviewRelay?
    nonisolated static let log = Logger(subsystem: "com.87dash.PatchyRemote", category: "preview")

    func start(link: any MacLink, address: String) async {
        problem = nil
        guard let state = link.state, let site = state.site(address) else {
            return fail(String(localized: "\(address) isn’t on this Mac anymore."))
        }
        guard state.serverRunning else {
            return fail(String(localized: "The server on your Mac is stopped. Start it, then try again."))
        }
        siteHosts = Set(state.sites.flatMap { [$0.address] + $0.aliases }.map { $0.lowercased() })
        let start = URL(string: "https://\(site.address)/")!
        startURL = start
        let configuration = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        configuration.websiteDataStore = store

        if link is DemoMacLink {
            isDemo = true
            let webView = makeWebView(configuration)
            webView.loadHTMLString(Self.demoPage(for: start), baseURL: start)
            return
        }
        relay?.stop()
        guard let relay = link.previewRelay() else {
            return fail(link.status == .connected
                ? String(localized: "Previewing sites needs a newer Patchy UI on your Mac. Update it, then try again.")
                : String(localized: "Not connected to your Mac. Check that it’s awake and Patchy UI is open, then try again."))
        }
        do {
            let info = try await link.previewInfo()
            root = info.rootCertificate.flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            Self.log.debug("root certificate: \(info.rootCertificate?.count ?? 0) bytes")
        } catch {
            return fail((error as? RemoteFailure)?.message ?? error.localizedDescription)
        }
        do {
            store.proxyConfigurations = [try await relay.start(domains: Array(siteHosts))]
        } catch {
            return fail(String(localized: "Couldn’t start the preview. Try again."))
        }
        self.relay = relay
        makeWebView(configuration).load(URLRequest(url: start))
    }

    /// Opens what was typed in the address bar. False when it isn't an address the browser can open.
    @discardableResult func go(to typed: String) -> Bool {
        guard let webView, let target = PreviewAddress.url(for: typed, current: url ?? startURL, siteHosts: siteHosts)
        else { return false }
        problem = nil
        if isDemo {
            webView.loadHTMLString(Self.demoPage(for: target), baseURL: target)
        } else {
            webView.load(URLRequest(url: target))
        }
        return true
    }

    func stop() {
        relay?.stop()
        relay = nil
    }

    func reload() {
        guard let webView else { return }
        if webView.url == nil, let startURL { webView.load(URLRequest(url: startURL)) } else { webView.reload() }
    }

    @discardableResult private func makeWebView(_ configuration: WKWebViewConfiguration) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true
        observations = [
            webView.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated { self?.url = view.url } },
            webView.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward } },
            webView.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            webView.observe(\.estimatedProgress) { [weak self] view, _ in MainActor.assumeIsolated { self?.progress = view.estimatedProgress } },
        ]
        self.webView = webView
        return webView
    }

    private func fail(_ message: String) {
        problem = message
    }

    // MARK: WKNavigationDelegate

    /// A site on the Mac is trusted only with the Mac's local certificate authority as its anchor;
    /// every other host gets the system's usual checks.
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
              siteHosts.contains(space.host.lowercased()) else {
            Self.log.debug("challenge \(space.authenticationMethod, privacy: .public) for \(space.host, privacy: .public): default")
            return completionHandler(.performDefaultHandling, nil)
        }
        guard let root, Self.trusts(trust, host: space.host, root: root) else {
            Self.log.error("challenge for \(space.host, privacy: .public): refused (root: \(self.root != nil))")
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    nonisolated static func trusts(_ trust: SecTrust, host: String, root: SecCertificate) -> Bool {
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        SecTrustSetAnchorCertificates(trust, [root] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// In demo mode a tapped link shows another made-up page instead of going to the network.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if isDemo, navigationAction.navigationType == .linkActivated, let target = navigationAction.request.url {
            decisionHandler(.cancel)
            webView.loadHTMLString(Self.demoPage(for: target), baseURL: target)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        show(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        show(error)
    }

    private func show(_ error: Error) {
        let error = error as NSError
        guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) else { return }
        let host = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host() ?? url?.host() ?? ""
        let onMac = siteHosts.contains(host.lowercased())
        switch (error.domain, error.code) {
        case (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted), (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
             (NSURLErrorDomain, NSURLErrorSecureConnectionFailed), (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate):
            fail(onMac
                ? String(localized: "\(host) didn’t prove it’s the site on your Mac, so it wasn’t opened. If you refreshed the certificates on the Mac, try again.")
                : error.localizedDescription)
        default:
            fail(onMac
                ? String(localized: "Couldn’t reach \(host) on your Mac. Check that the server is running and this device can reach the Mac, then try again.")
                : error.localizedDescription)
        }
    }

    // MARK: Demo

    static func demoPage(for url: URL) -> String {
        let host = url.host() ?? ""
        let path = url.path().isEmpty ? "/" : url.path()
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body{font:17px -apple-system,sans-serif;margin:0;padding:48px 24px;background:#1c1a18;color:#f4f1ee}
        h1{font-size:30px;margin:0 0 8px}p{color:#a39d96}a{color:#f19a4b}</style></head>
        <body><h1>\(host)</h1><p>Page \(path)</p><p>A made-up page in demo mode. On a real Mac, this is the site itself, served by your Mac.</p>
        <p><a href="https://\(host)/about">About us</a></p></body></html>
        """
    }
}
