import Foundation

/// Whether the server's PHP can use libvips, which Total CMS's ImageWorks uses (when it can) to
/// resize images several times faster and to write JPEG XL.
///
/// libvips is reached through PHP's FFI extension, so it needs three things: the `vips` Homebrew
/// formula, FFI built into PHP (Homebrew's PHP has it), and `ffi.enable=true`, since PHP's default
/// (`preload`) doesn't allow FFI in web requests. The setting belongs to a PHP version, not a site:
/// every site is served by the one active PHP.
public struct ImageProcessing: Sendable, Equatable {
    /// The PHP version (major.minor) this describes.
    public var php: String
    public var ffiLoaded: Bool
    /// `ffi.enable` as PHP reports it: `preload` (the default), `1` or `0`, or what a file set.
    public var ffiEnable: String
    /// The folder PHP reads extra `.ini` files from, if it has one.
    public var scanFolder: URL?
    public var vipsInstalled: Bool

    public init(php: String, ffiLoaded: Bool, ffiEnable: String, scanFolder: URL?, vipsInstalled: Bool) {
        self.php = php
        self.ffiLoaded = ffiLoaded
        self.ffiEnable = ffiEnable
        self.scanFolder = scanFolder
        self.vipsInstalled = vipsInstalled
    }

    /// FFI may be used in web requests. PHP turns `true`, `on` and `yes` in an ini file into `1`.
    public var ffiAllowed: Bool { ["1", "true", "on", "yes"].contains(ffiEnable.lowercased()) }

    public var ready: Bool { ffiLoaded && ffiAllowed && vipsInstalled }

    /// The app can finish the setup: PHP has FFI and reads a folder the setting file can go in.
    public var canSetUp: Bool { ffiLoaded && scanFolder != nil }

    // MARK: Asking PHP

    /// Asks PHP itself, with its normal settings, so the answer matches what Apache's PHP reads.
    static let probe = #"echo json_encode(["ffi" => extension_loaded("ffi"), "enable" => (string)ini_get("ffi.enable"), "scan" => PHP_CONFIG_FILE_SCAN_DIR]);"#

    public static func probeArguments() -> [String] { ["-r", probe] }

    /// Reads the probe's output. Nil when PHP printed something else (it failed to start).
    public static func parse(_ output: String, php: String, vipsInstalled: Bool) -> ImageProcessing? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"),
              let json = try? JSONSerialization.jsonObject(with: Data(output[start...end].utf8)) as? [String: Any],
              let ffi = json["ffi"] as? Bool else { return nil }
        let scan = (json["scan"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        return ImageProcessing(php: php, ffiLoaded: ffi, ffiEnable: json["enable"] as? String ?? "",
                               scanFolder: scan, vipsInstalled: vipsInstalled)
    }

    // MARK: The setting file

    /// A file of its own in PHP's `conf.d`, rather than an edit to php.ini: PHP reads it after
    /// php.ini, Homebrew upgrades leave it alone, and deleting it undoes the change.
    public static let settingFileName = "patchy-ui-imageworks.ini"

    public static let settingContents = """
        ; Added by Patchy UI so Total CMS's ImageWorks can use libvips through FFI.
        ; Delete this file and restart the server to undo.
        ffi.enable=true

        """

    public func settingFile() -> URL? { scanFolder?.appending(path: Self.settingFileName) }

    /// Writes the setting file, creating `conf.d` if PHP names one that isn't there yet.
    public func writeSetting() throws {
        guard let folder = scanFolder, let file = settingFile() else {
            throw CocoaError(.fileNoSuchFile)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.settingContents.write(to: file, atomically: true, encoding: .utf8)
    }

    /// For Show Details.
    public var summary: String {
        """
        PHP \(php)
        FFI extension: \(ffiLoaded ? "loaded" : "not loaded")
        ffi.enable = \(ffiEnable.isEmpty ? "(empty)" : ffiEnable)
        libvips: \(vipsInstalled ? "installed" : "not installed")
        Extra settings folder: \(scanFolder?.path ?? "(none)")
        """
    }
}
