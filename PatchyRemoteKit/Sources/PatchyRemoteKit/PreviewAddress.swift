import Foundation

/// What the preview's address bar opens for what was typed.
public enum PreviewAddress {
    /// - `/contact`, `contact?x=1`, `index.php`: a page on the site being shown.
    /// - `blog.test/news`, `www.northwind.test`, `example.com`: that address, over https. A first part
    ///   that ends like a file (`about.html`) is a page instead, unless it's one of `siteHosts`.
    /// - `http://…`, `https://…`: as typed.
    /// nil for empty input or a scheme other than http and https.
    public static func url(for typed: String, current: URL?, siteHosts: Set<String> = []) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if let scheme = text.range(of: "://") {
            let name = text[..<scheme.lowerBound].lowercased()
            guard name == "http" || name == "https" else { return nil }
            return URL(string: text)
        }
        let firstPart = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let first = firstPart.lowercased()
        let ending = first.split(separator: ".").last.map(String.init) ?? ""
        let looksLikeHost = siteHosts.contains(first)
            || (first.contains(".") && !first.hasPrefix(".") && !first.contains("?") && !first.contains("#")
                && !fileEndings.contains(ending))
        if looksLikeHost {
            return URL(string: "https://" + text)
        }
        guard let current, let host = current.host() else { return nil }
        var base = URLComponents()
        base.scheme = current.scheme ?? "https"
        base.host = host
        base.port = current.port
        let path = text.hasPrefix("/") ? text : "/" + text
        return URL(string: path, relativeTo: base.url)?.absoluteURL
    }

    static let fileEndings: Set<String> = ["php", "html", "htm", "xml", "txt", "json", "js", "css", "map", "md",
                                           "jpg", "jpeg", "png", "gif", "webp", "avif", "jxl", "svg", "ico", "pdf", "zip",
                                           "twig", "rss", "atom", "csv", "woff", "woff2", "mp4", "mp3", "webmanifest"]

    /// What the bar shows for a page: the address without `https://`, and without a lone trailing slash.
    public static func display(_ url: URL?) -> String {
        guard let url else { return "" }
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasSuffix("/"), text.filter({ $0 == "/" }).count == 1 { text.removeLast() }
        return text
    }
}
