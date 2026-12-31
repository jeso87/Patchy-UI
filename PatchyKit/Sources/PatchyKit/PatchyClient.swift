import Foundation

/// Reads Patchy's state and makes changes, all through the `patchy` command and its `--json` output.
public struct PatchyClient: Sendable {
    public typealias Output = @Sendable (String) -> Void

    public let environment: PatchyEnvironment

    public init(environment: PatchyEnvironment) {
        self.environment = environment
    }

    // MARK: Reading

    /// Everything the app shows, read fresh from `status`, `list` and `version`. Nil when Patchy
    /// couldn't say, such as an older Patchy without `--json`; `version()` still answers then.
    public func snapshot() async -> PatchySnapshot? {
        async let status = patchy(["status", "--json"])
        async let list = patchy(["list", "--json"])
        async let version = version()
        guard let status = PatchyJSON.document(PatchyJSON.Status.self, in: await status.output),
              let list = PatchyJSON.document(PatchyJSON.List.self, in: await list.output) else { return nil }
        return PatchySnapshot(status: status, list: list, version: await version)
    }

    public func version() async -> PatchyVersion? {
        PatchyVersion.parse(await patchy(["version", "--json"]).output)
    }

    // MARK: Commands

    /// Runs `patchy`. With `--json` nothing prompts; sudo asks through `askpass` when given.
    public func patchy(_ arguments: [String], askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await ProcessRunner.run(environment.patchyBinary, arguments,
                                environment: environment.processEnvironment(extra: askpass?.environment ?? [:]),
                                onOutput: onOutput)
    }

    /// A changing command, with `--json` so it reports a result line with a stable error code.
    private func change(_ arguments: [String], askpass: AskpassServer?, onOutput: Output?) async -> CommandResult {
        await patchy(arguments + ["--json"], askpass: askpass, onOutput: onOutput)
    }

    public func start(askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["start"], askpass: askpass, onOutput: onOutput)
    }

    public func stop(askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["stop"], askpass: askpass, onOutput: onOutput)
    }

    public func restart(askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["restart"], askpass: askpass, onOutput: onOutput)
    }

    /// The app shows its own warning before a real address, so `--yes` answers Patchy's.
    public func addSite(address: String, folder: String, includeWWW: Bool,
                        askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["add", address, folder, "--yes", includeWWW ? "--www" : "--no-www"], askpass: askpass, onOutput: onOutput)
    }

    public func removeSites(_ addresses: [String], askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["rm"] + addresses, askpass: askpass, onOutput: onOutput)
    }

    /// Points a site at another folder. Patchy checks the change, puts the site back if Apache
    /// rejects it, and restarts a running server.
    public func changeFolder(of address: String, to folder: String,
                             askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["folder", address, folder], askpass: askpass, onOutput: onOutput)
    }

    public func switchPHP(to version: String, askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["php", version], askpass: askpass, onOutput: onOutput)
    }

    /// Regenerates every certificate, then restarts a running server so it uses them.
    public func refreshCertificates(askpass: AskpassServer? = nil, onOutput: Output? = nil) async -> CommandResult {
        await change(["refresh-certs"], askpass: askpass, onOutput: onOutput)
    }

    /// Disconnects the sharing domain. Patchy deletes each site's tunnel on Cloudflare; one it
    /// couldn't delete comes back as a `tunnel_delete_failed` warning.
    public func resetSharing(onOutput: Output? = nil) async -> CommandResult {
        await change(["share", "reset"], askpass: nil, onOutput: onOutput)
    }

    /// With `SUDO_ASKPASS` set, `patchy trust` needs no terminal.
    public func setUpTrust(askpass: AskpassServer, onOutput: Output? = nil) async -> CommandResult {
        await change(["trust"], askpass: askpass, onOutput: onOutput)
    }

    /// Patchy's one-time setup. It doesn't take `--json`, so success is its exit code; it asks for a
    /// password through `askpass` when it edits `/etc/hosts`. Safe to run again.
    public func runSetup(askpass: AskpassServer, onOutput: Output? = nil) async -> CommandResult {
        await patchy(["setup"], askpass: askpass, onOutput: onOutput)
    }

    /// Installs cloudflared, which `patchy share` needs. Patchy's formula depends on it, so this
    /// is only for a Patchy installed some other way. With `installComposer` and `installVips`, the only places the app runs Homebrew.
    public func installCloudflared(onOutput: Output? = nil) async -> CommandResult {
        await ProcessRunner.run(environment.brewPrefix.appending(path: "bin/brew"), ["install", "cloudflared"],
                                environment: environment.processEnvironment(), onOutput: onOutput)
    }

    /// Installs Composer, which installing Total CMS and updating Composer sites need.
    public func installComposer(onOutput: Output? = nil) async -> CommandResult {
        await ProcessRunner.run(environment.brewPrefix.appending(path: "bin/brew"), ["install", "composer"],
                                environment: environment.processEnvironment(), onOutput: onOutput)
    }

    /// Installs libvips, which Total CMS's ImageWorks uses for faster images and JPEG XL.
    public func installVips(onOutput: Output? = nil) async -> CommandResult {
        await ProcessRunner.run(environment.brewPrefix.appending(path: "bin/brew"), ["install", "vips"],
                                environment: environment.processEnvironment(), onOutput: onOutput)
    }

    /// The certificate (DER) of mkcert's local CA, which signs Patchy's site certificates, for Patchy
    /// Remote's in-app browser. Asks mkcert where it keeps the CA (`mkcert -CAROOT`) and reads only the
    /// public `rootCA.pem`, never the key. Nil when mkcert or the file isn't there.
    public func localCARootCertificate() async -> Data? {
        let result = await ProcessRunner.run(environment.brewPrefix.appending(path: "bin/mkcert"), ["-CAROOT"],
                                             environment: environment.processEnvironment())
        guard result.succeeded else { return nil }
        let folder = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty, let pem = try? String(contentsOf: URL(fileURLWithPath: folder).appending(path: "rootCA.pem"), encoding: .utf8)
        else { return nil }
        return Self.certificateDER(fromPEM: pem)
    }

    /// The first certificate in a PEM file, as DER.
    public static func certificateDER(fromPEM pem: String) -> Data? {
        guard let begin = pem.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = pem.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<pem.endIndex) else { return nil }
        let base64 = pem[begin.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
        return Data(base64Encoded: String(base64))
    }

    /// Asks a PHP version whether it can use libvips. Nil when that PHP couldn't answer.
    public func imageProcessing(php: String) async -> ImageProcessing? {
        let result = await ProcessRunner.run(environment.phpBinary(version: php), ImageProcessing.probeArguments(),
                                             environment: environment.processEnvironment())
        guard result.succeeded else { return nil }
        return ImageProcessing.parse(result.output, php: php, vipsInstalled: environment.vipsInstalled)
    }

    /// Runs a Composer command. Composer isn't Patchy, so its result is judged by the caller re-reading the folder.
    public func run(_ command: ComposerCommand, onOutput: Output? = nil) async -> CommandResult {
        await ProcessRunner.run(command.executable, command.arguments, environment: command.environment, onOutput: onOutput)
    }
}
