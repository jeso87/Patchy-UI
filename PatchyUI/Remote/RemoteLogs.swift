import Foundation
import PatchyKit
import PatchyRemoteKit

/// The end of a site's error or access log, for Patchy Remote's Errors and Visits tabs.
enum RemoteLogs {
    /// The most lines one answer carries, as the Mac's tab shows at most 500.
    static let maxLines = 500
    /// How far back from the end of the file to look; plenty for 500 lines.
    static let tailBytes: UInt64 = 256 * 1024

    /// The last `count` whole lines of `file`, oldest first. Empty when the file is missing.
    static func tail(of file: URL, count: Int) -> [String] {
        let count = min(max(count, 1), maxLines)
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        // Starting mid-file, the first piece is part of a line.
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return Array(lines.suffix(count))
    }

    /// The answer to `readLog`, read off the main thread.
    static func read(site: Site, kind: RemoteLogKind, lines: Int) async -> RemoteLog {
        let path = kind == .errors ? site.errorLog : site.accessLog
        let (tail, counts) = await Task.detached(priority: .utility) {
            let tail = path.map { Self.tail(of: URL(fileURLWithPath: $0), count: lines) } ?? []
            return (tail, LogCounts.today(errorLog: site.errorLog, accessLog: site.accessLog))
        }.value
        let summary = kind == .errors ? Phrases.errorsToday(counts.errors) : Phrases.visitsToday(counts.visits)
        return RemoteLog(address: site.address, kind: kind, lines: tail, summary: summary)
    }

    /// Today's counts for every site, read off the main thread.
    static func counts(for sites: [Site]) async -> [String: LogCounts] {
        await Task.detached(priority: .utility) {
            var counts: [String: LogCounts] = [:]
            for site in sites { counts[site.address] = LogCounts.today(errorLog: site.errorLog, accessLog: site.accessLog) }
            return counts
        }.value
    }

    /// Each site's Composer project, looked up off the main thread.
    static func composerProjects(for sites: [Site]) async -> [String: ComposerProject] {
        await Task.detached(priority: .utility) {
            var projects: [String: ComposerProject] = [:]
            for site in sites {
                if let project = ComposerProject.find(siteFolder: URL(fileURLWithPath: site.folder)) { projects[site.address] = project }
            }
            return projects
        }.value
    }
}
