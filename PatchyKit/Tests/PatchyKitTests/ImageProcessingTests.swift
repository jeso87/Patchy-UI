import Foundation
import Testing
@testable import PatchyKit

@Suite struct ImageProcessingTests {
    let scan = #"{"ffi":true,"enable":"preload","scan":"\/opt\/homebrew\/etc\/php\/8.5\/conf.d"}"#

    @Test func homebrewDefaultIsNotReady() throws {
        let state = try #require(ImageProcessing.parse(scan, php: "8.5", vipsInstalled: true))
        #expect(state.ffiLoaded)
        #expect(!state.ffiAllowed)
        #expect(!state.ready)
        #expect(state.canSetUp)
        #expect(state.settingFile()?.path == "/opt/homebrew/etc/php/8.5/conf.d/patchy-ui-imageworks.ini")
    }

    @Test func enabledWithVipsIsReady() throws {
        let output = scan.replacingOccurrences(of: "preload", with: "1")
        #expect(ImageProcessing.parse(output, php: "8.5", vipsInstalled: true)?.ready == true)
        #expect(ImageProcessing.parse(output, php: "8.5", vipsInstalled: false)?.ready == false)
    }

    @Test func spellingsOfTrue() {
        for value in ["1", "true", "On", "YES"] {
            #expect(ImageProcessing(php: "8.5", ffiLoaded: true, ffiEnable: value, scanFolder: nil, vipsInstalled: true).ffiAllowed)
        }
        for value in ["0", "preload", ""] {
            #expect(!ImageProcessing(php: "8.5", ffiLoaded: true, ffiEnable: value, scanFolder: nil, vipsInstalled: true).ffiAllowed)
        }
    }

    @Test func noFFIOrNoFolderCantBeSetUp() throws {
        let noFFI = try #require(ImageProcessing.parse(#"{"ffi":false,"enable":"preload","scan":"/x"}"#, php: "8.5", vipsInstalled: true))
        #expect(!noFFI.canSetUp)
        let noFolder = try #require(ImageProcessing.parse(#"{"ffi":true,"enable":"preload","scan":""}"#, php: "8.5", vipsInstalled: true))
        #expect(noFolder.scanFolder == nil)
        #expect(!noFolder.canSetUp)
    }

    @Test func skipsNoiseAroundTheJSON() {
        #expect(ImageProcessing.parse("PHP Warning: something\n" + scan + "\n", php: "8.5", vipsInstalled: false) != nil)
        #expect(ImageProcessing.parse("Fatal error", php: "8.5", vipsInstalled: false) == nil)
    }

    @Test func writesTheSettingFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ImageProcessingTests-\(UUID().uuidString)/conf.d")
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let state = ImageProcessing(php: "8.5", ffiLoaded: true, ffiEnable: "preload", scanFolder: folder, vipsInstalled: false)
        try state.writeSetting()
        let text = try String(contentsOf: try #require(state.settingFile()), encoding: .utf8)
        #expect(text.contains("\nffi.enable=true\n"))
    }

    /// The probe runs under a real PHP when one is installed, so its script stays valid PHP.
    @Test func probeRunsUnderHomebrewPHP() async throws {
        let php = URL(fileURLWithPath: "/opt/homebrew/bin/php")
        guard FileManager.default.isExecutableFile(atPath: php.path) else { return }
        let env = PatchyEnvironment(brewPrefix: URL(fileURLWithPath: "/opt/homebrew"))
        let result = await ProcessRunner.run(php, ImageProcessing.probeArguments(), environment: env.processEnvironment())
        #expect(ImageProcessing.parse(result.output, php: "x", vipsInstalled: false) != nil)
    }

    // MARK: Which projects

    @Test func projectWithVipsPackage() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ImageProcessingTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appending(path: "public")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try #"{"require":{"totalcms/cms":"dev-develop"}}"#.write(to: root.appending(path: "composer.json"), atomically: true, encoding: .utf8)
        #expect(ComposerProject.find(siteFolder: site)?.usesVips == false)
        let vips = root.appending(path: "vendor/jcupitt/vips")
        try FileManager.default.createDirectory(at: vips, withIntermediateDirectories: true)
        try "{}".write(to: vips.appending(path: "composer.json"), atomically: true, encoding: .utf8)
        #expect(ComposerProject.find(siteFolder: site)?.usesVips == true)
    }
}
