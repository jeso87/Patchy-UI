import Foundation
import Testing
@testable import PatchyRemoteKit

@Suite struct PreviewAddressTests {
    let page = URL(string: "https://northwind.test/shop/cart?x=1")!

    func url(_ typed: String) -> String? { PreviewAddress.url(for: typed, current: page)?.absoluteString }

    @Test func pathsStayOnTheSiteShown() {
        #expect(url("/contact") == "https://northwind.test/contact")
        #expect(url("contact") == "https://northwind.test/contact")
        #expect(url("/blog?page=2#top") == "https://northwind.test/blog?page=2#top")
        #expect(url("about/team") == "https://northwind.test/about/team")
        #expect(url("index.php") == "https://northwind.test/index.php")
        #expect(url("about.html?x=1") == "https://northwind.test/about.html?x=1")
        #expect(url("sitemap.xml") == "https://northwind.test/sitemap.xml")
    }

    @Test func aSiteNamedLikeAFileIsStillASite() {
        #expect(PreviewAddress.url(for: "docs.md/intro", current: page, siteHosts: ["docs.md"])?.absoluteString == "https://docs.md/intro")
    }

    @Test func addressesOpenOverHTTPS() {
        #expect(url("blog.test/news") == "https://blog.test/news")
        #expect(url("www.northwind.test") == "https://www.northwind.test")
        #expect(url("  harbor-yoga.test  ") == "https://harbor-yoga.test")
        #expect(url("example.com") == "https://example.com")
    }

    @Test func fullURLsAreKept() {
        #expect(url("http://northwind.test/old") == "http://northwind.test/old")
        #expect(url("https://example.com/x") == "https://example.com/x")
        #expect(url("HTTPS://northwind.test/") == "HTTPS://northwind.test/")
    }

    @Test func nonsenseIsRefused() {
        #expect(url("") == nil)
        #expect(url("   ") == nil)
        #expect(url("two words") == nil)
        #expect(url("javascript://alert(1)") == nil)
        #expect(url("file:///etc/passwd") == nil)
        #expect(PreviewAddress.url(for: "/contact", current: nil) == nil)
    }

    @Test func theBarShowsAShortAddress() {
        #expect(PreviewAddress.display(URL(string: "https://northwind.test/")) == "northwind.test")
        #expect(PreviewAddress.display(URL(string: "https://northwind.test/shop/")) == "northwind.test/shop/")
        #expect(PreviewAddress.display(page) == "northwind.test/shop/cart?x=1")
        #expect(PreviewAddress.display(nil) == "")
    }
}
